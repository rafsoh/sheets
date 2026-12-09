#!/usr/bin/env python3
"""Choose Sheets' TestFlight build number and describe upload failures.

This is the Sheets counterpart of Dime's fastlane/lib/testflight_ci.rb.
The next build is one higher than App Store Connect and, for the same
marketing version, one higher than the number committed in the project.
Nothing here prints the API key. The workflow does not commit the number
back to main: the next run asks App Store Connect again, so there is no
push and no second upload.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

APP_IDENTIFIER = "com.rafaelsoh.sheets"
TEAM_ID = "5UNNTHMF44"
APP_ID = "6841656343"
API_ROOT = "https://api.appstoreconnect.apple.com"

# Versions Apple will not accept another build for. The upload is still
# checked for the messages scripts/testflight.sh handles; this list only
# avoids archiving a version that is already approved or released.
CLOSED_STATES = frozenset(
    {
        "READY_FOR_SALE",
        "READY_FOR_DISTRIBUTION",
        "PROCESSING_FOR_DISTRIBUTION",
        "PROCESSING_FOR_APP_STORE",
        "PENDING_DEVELOPER_RELEASE",
        "PENDING_APPLE_RELEASE",
        "PREORDER_READY_FOR_SALE",
        "REMOVED_FROM_SALE",
        "DEVELOPER_REMOVED_FROM_SALE",
        "REPLACED_WITH_NEW_VERSION",
    }
)

_VERSION_RE = re.compile(r"^[ \t]*MARKETING_VERSION = \"?([^;\"\n]+)\"?[ \t]*;", re.M)
_BUILD_RE = re.compile(r"^[ \t]*CURRENT_PROJECT_VERSION = \"?(\d+)\"?[ \t]*;", re.M)
_EXPORT_NAME = re.compile(r"^[A-Z0-9]+$")
_SHELL_KEYS = frozenset(
    {
        "MARKETING_VERSION",
        "BUILD_NUMBER",
        "LATEST_UPLOADED",
        "COMMITTED_VERSION",
        "COMMITTED_BUILD",
        "NEXT_BUILD",
        "HAS_TESTS",
        "KIND",
        "RETRY",
    }
)


def version_parts(version: str) -> list[int]:
    parts = str(version).split(".")
    if not 1 <= len(parts) <= 3 or not all(part.isdigit() for part in parts):
        raise ValueError(f"Marketing version must look like 1, 1.0, or 1.0.1 (got {version!r})")
    return [int(part) for part in parts]


def compare_versions(left: str, right: str) -> int:
    left_parts = version_parts(left)
    right_parts = version_parts(right)
    width = max(len(left_parts), len(right_parts))
    left_parts += [0] * (width - len(left_parts))
    right_parts += [0] * (width - len(right_parts))
    if left_parts < right_parts:
        return -1
    if left_parts > right_parts:
        return 1
    return 0


def next_patch_version(version: str) -> str:
    parts = version_parts(version)
    parts[-1] += 1
    return ".".join(str(part) for part in parts)


def choose_marketing_version(project_version: str, versions: list[tuple[str, str]] | None) -> str:
    """Pick a version Apple will still accept builds for.

    versions is [(version_string, app_store_state), ...] or None when the
    catalog could not be listed. None keeps the project version and lets the
    upload retry if Apple says that version is closed.
    """
    version_parts(project_version)
    if versions is None:
        return project_version

    released = [version for version, state in versions if state in CLOSED_STATES]
    version = project_version
    if released:
        latest_released = released[0]
        for candidate in released[1:]:
            if compare_versions(candidate, latest_released) > 0:
                latest_released = candidate
        if compare_versions(version, latest_released) <= 0:
            version = next_patch_version(latest_released)

    for _ in range(5):
        state = next((item_state for item_version, item_state in versions if item_version == version), None)
        if state not in CLOSED_STATES:
            return version
        version = next_patch_version(version)
    raise ValueError(
        f"No open App Store version within 5 patch bumps of {project_version}. "
        "Raise MARKETING_VERSION in project.yml."
    )


def next_build_number(latest_uploaded: int, committed: int, same_version: bool) -> int:
    """One higher than TestFlight, and one higher than git for this version.

    A new marketing version starts from TestFlight (build 1 when nothing has
    been uploaded for it). 1.0 with TestFlight build 6 and git build 6 is 7.
    """
    latest = int(latest_uploaded)
    floor = int(committed) if same_version else 0
    if latest < 0 or floor < 0:
        raise ValueError("build numbers must be zero or positive")
    return max(latest, floor) + 1


def failure_kind(log: str) -> str:
    text = log or ""
    if re.search(r"closed for new build submissions", text, re.I) or re.search(
        r"must contain a higher version than that of the previously approved version", text, re.I
    ):
        return "version_closed"
    if (
        re.search(r"redundant binary upload", text, re.I)
        or re.search(r"must be higher than the previously uploaded version", text, re.I)
        or re.search(r"build number .+ has already been used", text, re.I)
    ):
        return "build_taken"
    return "other"


def cloud_signing_denied(log: str) -> bool:
    return re.search(r"Cloud signing permission error|cloud-managed distribution certificates", log or "", re.I) is not None


def certificate_limit_reached(log: str) -> bool:
    return re.search(r"maximum number of certificates", log or "", re.I) is not None


def certificate_limit_message() -> str:
    return "\n".join(
        [
            f"Apple refused a new certificate because team {TEAM_ID} has reached the maximum number of certificates.",
            'TestFlight CI creates an "Apple Development: Created via API" certificate when the runner keychain has no Development identity.',
            "",
            "Revoke those CI certificates, then add the existing development certificate as repository secrets:",
            f"1. In the Apple Developer portal, open Certificates for team {TEAM_ID} and revoke every certificate named \"Apple Development: Created via API\". Leave \"Apple Development: Rafael Soh\" in place.",
            "2. On the Mac that holds that certificate: Keychain Access > My Certificates > Apple Development: Rafael Soh > Export, as a .p12.",
            "3. Base64-encode the .p12 and set DEV_CERT_P12_BASE64 and DEV_CERT_PASSWORD. The commands are in the TestFlight section of README.md.",
            "4. Run the TestFlight workflow again. It imports the .p12 into a temporary keychain so Xcode reuses that identity.",
        ]
    )


def cloud_signing_message() -> str:
    return (
        "Xcode refused cloud signing. The App Store Connect API key has to be a team key "
        "with the Admin role. See the TestFlight section of README.md."
    )


def failure_summary(log: str) -> str:
    lines = (log or "").splitlines()
    picked = [
        line
        for line in lines
        if re.search(
            r"error:|EXPORT FAILED|ARCHIVE FAILED|closed for new build|previously approved version|Redundant Binary|already been used|Cloud signing|maximum number of certificates",
            line,
            re.I,
        )
    ]
    if not picked:
        picked = lines[-30:]
    return "\n".join(picked[-40:])


def redact(text: str, secrets: list[str]) -> str:
    redacted = text or ""
    for secret in secrets:
        if not secret:
            continue
        for line in str(secret).splitlines():
            token = line.strip()
            if len(token) < 12:
                continue
            redacted = redacted.replace(token, "[redacted]")
    return redacted


def decode_asc_p8(material: str | None) -> str:
    if material is None or not material.strip():
        raise ValueError("ASC_KEY_P8 is empty. Set it to the .p8 file's PEM text.")
    pem = material.strip()
    if "-----BEGIN PRIVATE KEY-----" not in pem:
        raise ValueError("ASC_KEY_P8 must be the .p8 PEM text, starting with -----BEGIN PRIVATE KEY-----.")
    if not pem.endswith("\n"):
        pem += "\n"
    return pem


def assert_openssl_key(path: str) -> None:
    result = subprocess.run(["openssl", "pkey", "-in", path, "-noout"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    if result.returncode != 0:
        raise ValueError("ASC_KEY_P8 is not a private key OpenSSL can read. The key was not printed.")


def materialize_api_key(key_id: str, directory: str, pem: str, check: bool = True) -> str:
    if not re.fullmatch(r"[A-Za-z0-9]+", key_id or ""):
        raise ValueError("ASC_KEY_ID must be alphanumeric")
    decoded = decode_asc_p8(pem)
    key_dir = os.path.join(directory, "asc-private-keys")
    os.makedirs(key_dir, mode=0o700, exist_ok=True)
    os.chmod(key_dir, 0o700)
    path = os.path.join(key_dir, f"AuthKey_{key_id}.p8")
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    fd = os.open(path, flags, 0o600)
    try:
        os.write(fd, decoded.encode())
    finally:
        os.close(fd)
    os.chmod(path, 0o600)
    try:
        if check:
            assert_openssl_key(path)
    except Exception:
        try:
            os.remove(path)
        except OSError:
            pass
        raise
    return path


def read_marketing_version(contents: str) -> str:
    values = list(dict.fromkeys(part.strip() for part in _VERSION_RE.findall(contents)))
    if not values:
        raise ValueError("MARKETING_VERSION is missing from the Xcode project")
    if len(values) > 1:
        raise ValueError(f"MARKETING_VERSION differs across configurations: {', '.join(values)}")
    version_parts(values[0])
    return values[0]


def read_build_number(contents: str) -> int:
    values = list(dict.fromkeys(_BUILD_RE.findall(contents)))
    if not values:
        raise ValueError("CURRENT_PROJECT_VERSION is missing from the Xcode project")
    if len(values) > 1:
        raise ValueError(f"CURRENT_PROJECT_VERSION differs across configurations: {', '.join(values)}")
    return int(values[0])


def has_test_targets(contents: str) -> bool:
    return (
        "com.apple.product-type.bundle.unit-test" in contents
        or "com.apple.product-type.bundle.ui-testing" in contents
    )


def export_options_plist(team_id: str = TEAM_ID) -> str:
    if not _EXPORT_NAME.fullmatch(team_id):
        raise ValueError("team id must be alphanumeric")
    # method, destination, and signing match scripts/testflight.sh. Apple must
    # not renumber the build: the number was chosen from TestFlight above.
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>teamID</key>
	<string>{team_id}</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
"""


def plist_bool(text: str, key: str) -> bool | None:
    match = re.search(rf"<key>{re.escape(key)}</key>\s*<(true|false)\s*/?\s*>", text)
    if not match:
        return None
    return match.group(1) == "true"


def encryption_is_false(plist_text: str) -> bool:
    value = plist_bool(plist_text, "ITSAppUsesNonExemptEncryption")
    if value is None:
        raise ValueError("ITSAppUsesNonExemptEncryption is missing from Info.plist")
    return value is False


def project_yml_encryption_is_false(text: str) -> bool:
    if re.search(r"(?m)^[ \t]*ITSAppUsesNonExemptEncryption:[ \t]*false[ \t]*$", text):
        return True
    if re.search(r"(?m)^[ \t]*ITSAppUsesNonExemptEncryption:", text):
        return False
    raise ValueError("ITSAppUsesNonExemptEncryption is missing from project.yml")


def _der_len(data: bytes, index: int) -> tuple[int, int]:
    if index >= len(data):
        raise ValueError("truncated DER")
    first = data[index]
    index += 1
    if first < 0x80:
        return first, index
    count = first & 0x7F
    if count == 0 or index + count > len(data):
        raise ValueError("bad DER length")
    return int.from_bytes(data[index : index + count], "big"), index + count


def _der_int(data: bytes, index: int) -> tuple[int, int]:
    if index >= len(data) or data[index] != 0x02:
        raise ValueError("ECDSA signature integer is missing")
    length, index = _der_len(data, index + 1)
    if length < 1 or index + length > len(data):
        raise ValueError("truncated ECDSA integer")
    value = int.from_bytes(data[index : index + length], "big")
    return value, index + length


def der_to_raw(der: bytes, size: int = 32) -> bytes:
    if not der or der[0] != 0x30:
        raise ValueError("ECDSA signature is not a DER sequence")
    seq_len, index = _der_len(der, 1)
    if index + seq_len != len(der):
        raise ValueError("trailing data in ECDSA signature")
    r, index = _der_int(der, index)
    s, index = _der_int(der, index)
    if index != len(der):
        raise ValueError("trailing data after ECDSA integers")
    return _fixed(r, size) + _fixed(s, size)


def _fixed(value: int, size: int) -> bytes:
    raw = value.to_bytes(size, "big")
    if int.from_bytes(raw, "big") != value:
        raise ValueError("ECDSA component does not fit")
    return raw


def raw_to_der(raw: bytes) -> bytes:
    if len(raw) != 64:
        raise ValueError("raw ECDSA signature must be 64 bytes")

    def enc_int(value: int) -> bytes:
        blob = value.to_bytes((value.bit_length() + 7) // 8 or 1, "big")
        if blob[0] & 0x80:
            blob = b"\x00" + blob
        if len(blob) > 127:
            raise ValueError("ECDSA integer is too long")
        return bytes([0x02, len(blob)]) + blob

    body = enc_int(int.from_bytes(raw[:32], "big")) + enc_int(int.from_bytes(raw[32:], "big"))
    if len(body) > 127:
        raise ValueError("ECDSA signature is too long")
    return bytes([0x30, len(body)]) + body


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def sign_es256(pem: str, message: bytes) -> bytes:
    fd, path = tempfile.mkstemp(prefix="asc-sign-", suffix=".pem")
    os.close(fd)
    os.chmod(path, 0o600)
    try:
        Path(path).write_text(pem)
        os.chmod(path, 0o600)
        result = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", path],
            input=message,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if result.returncode != 0 or not result.stdout:
            raise ValueError("Could not sign the App Store Connect token. ASC_KEY_P8 was not printed.")
        return der_to_raw(result.stdout)
    finally:
        try:
            os.remove(path)
        except OSError:
            pass


def build_asc_jwt(pem: str, key_id: str, issuer_id: str, now: int | None = None) -> str:
    if not re.fullmatch(r"[A-Za-z0-9]+", key_id or ""):
        raise ValueError("ASC_KEY_ID must be alphanumeric")
    if not re.fullmatch(r"[0-9a-fA-F-]{30,40}", issuer_id or ""):
        raise ValueError("ASC_ISSUER_ID should be the UUID from App Store Connect. The value was not printed.")
    if now is None:
        now = int(time.time())
    header = _b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}, separators=(",", ":")).encode())
    payload = _b64url(
        json.dumps(
            {"iss": issuer_id, "iat": now - 60, "exp": now + 1140, "aud": "appstoreconnect-v1"},
            separators=(",", ":"),
        ).encode()
    )
    signing_input = f"{header}.{payload}".encode()
    signature = sign_es256(pem, signing_input)
    return f"{header}.{payload}.{_b64url(signature)}"


def builds_url(version: str) -> str:
    version_parts(version)
    quoted = urllib.parse.quote(version, safe="")
    return (
        f"{API_ROOT}/v1/builds?filter[app]={APP_ID}"
        f"&filter[preReleaseVersion.version]={quoted}"
        "&fields[builds]=version&limit=200"
    )


def versions_url() -> str:
    return (
        f"{API_ROOT}/v1/apps/{APP_ID}/appStoreVersions?filter[platform]=IOS"
        "&fields[appStoreVersions]=versionString,appStoreState&limit=200"
    )


def fetch_json(url: str, token: str, timeout: int = 60) -> dict:
    request = urllib.request.Request(
        url,
        headers={"Authorization": f"Bearer {token}", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            body = response.read().decode("utf-8")
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", "replace")
        path = exc.geturl().split("?", 1)[0]
        message = f"App Store Connect returned HTTP {exc.code} for {path}."
        snippet = " ".join(redact(detail, [token]).split())[:400]
        if snippet:
            message += " " + snippet
        raise RuntimeError(message) from None
    except urllib.error.URLError as exc:
        raise RuntimeError(f"Could not reach App Store Connect ({exc.reason}).") from None
    try:
        payload = json.loads(body)
    except json.JSONDecodeError as exc:
        raise RuntimeError("App Store Connect returned a response that is not JSON.") from exc
    if not isinstance(payload, dict):
        raise RuntimeError("App Store Connect returned an unexpected response.")
    return payload


def iter_pages(url: str, token: str, fetch) -> list[dict]:
    pages = []
    seen = set()
    while url:
        if url in seen or len(pages) >= 10:
            raise RuntimeError("App Store Connect pagination did not finish within 10 pages.")
        seen.add(url)
        payload = fetch(url, token)
        pages.append(payload)
        nxt = (payload.get("links") or {}).get("next")
        url = nxt if isinstance(nxt, str) and nxt.startswith(API_ROOT + "/") else ""
    return pages


def build_numbers_from_payload(payload: dict) -> list[int]:
    numbers = []
    for item in payload.get("data") or []:
        version = (item.get("attributes") or {}).get("version")
        if version is None:
            continue
        text = str(version).strip()
        if text.isdigit():
            numbers.append(int(text))
    return numbers


def versions_from_payload(payload: dict) -> list[tuple[str, str]]:
    found = []
    for item in payload.get("data") or []:
        attrs = item.get("attributes") or {}
        version = attrs.get("versionString")
        state = attrs.get("appStoreState")
        if version and state:
            found.append((str(version), str(state)))
    return found


def latest_build(numbers: list[int]) -> int:
    return max(numbers) if numbers else 0


def collect_build_numbers(version: str, token: str, fetch=fetch_json) -> list[int]:
    numbers: list[int] = []
    for page in iter_pages(builds_url(version), token, fetch):
        numbers.extend(build_numbers_from_payload(page))
    return numbers


def collect_versions(token: str, fetch=fetch_json) -> list[tuple[str, str]]:
    found: list[tuple[str, str]] = []
    for page in iter_pages(versions_url(), token, fetch):
        found.extend(versions_from_payload(page))
    return found


def load_private_key(path: str) -> str:
    try:
        pem = Path(path).read_text()
    except OSError as exc:
        raise ValueError(f"Could not read the API key file ({exc.strerror}).") from None
    return decode_asc_p8(pem)


def query_latest(key_path: str, key_id: str, issuer_id: str, version: str, fetch=fetch_json) -> int:
    token = build_asc_jwt(load_private_key(key_path), key_id, issuer_id)
    print(f"Reading TestFlight builds for {version}.", file=sys.stderr)
    return latest_build(collect_build_numbers(version, token, fetch))


def query_plan(
    key_path: str,
    key_id: str,
    issuer_id: str,
    project_version: str,
    committed_build: int,
    force_version: str | None = None,
    at_least_build: int = 0,
    fetch=fetch_json,
) -> tuple[str, int, int]:
    token = build_asc_jwt(load_private_key(key_path), key_id, issuer_id)
    if force_version:
        version = force_version
        version_parts(version)
    else:
        print("Reading App Store versions.", file=sys.stderr)
        version = choose_marketing_version(project_version, collect_versions(token, fetch))
    print(f"Reading TestFlight builds for {version}.", file=sys.stderr)
    latest = latest_build(collect_build_numbers(version, token, fetch))
    build = next_build_number(latest, committed_build, version == project_version)
    if at_least_build:
        build = max(build, int(at_least_build))
    if build < 1:
        raise ValueError("refusing to upload build 0")
    return version, build, latest


def emit(key: str, value: object, pattern: str) -> None:
    if key not in _SHELL_KEYS:
        raise ValueError("refusing to export a value")
    text = str(value)
    if not re.fullmatch(pattern, text):
        raise ValueError(f"refusing to export {key}")
    print(f"{key}={text}")


def credentials_from_env() -> tuple[str, str]:
    key_id = os.environ.get("ASC_KEY_ID", "")
    issuer_id = os.environ.get("ASC_ISSUER_ID", "")
    if not key_id or not issuer_id:
        raise ValueError("ASC_KEY_ID and ASC_ISSUER_ID must be set. See the TestFlight section of README.md.")
    return key_id, issuer_id


def secrets_from_env() -> list[str]:
    return [os.environ.get("ASC_KEY_P8", ""), os.environ.get("DEV_CERT_P12_BASE64", ""), os.environ.get("DEV_CERT_PASSWORD", "")]


def cmd_read_project(args: argparse.Namespace) -> None:
    text = Path(args.pbxproj).read_text()
    emit("MARKETING_VERSION", read_marketing_version(text), r"\d+(\.\d+){0,2}")
    emit("BUILD_NUMBER", read_build_number(text), r"[0-9]+")


def cmd_has_tests(args: argparse.Namespace) -> None:
    text = Path(args.pbxproj).read_text()
    emit("HAS_TESTS", "true" if has_test_targets(text) else "false", r"true|false")


def cmd_check_encryption(args: argparse.Namespace) -> None:
    plist = Path(args.plist).read_text()
    project = Path(args.project_yml).read_text()
    if not encryption_is_false(plist) or not project_yml_encryption_is_false(project):
        raise ValueError(
            "ITSAppUsesNonExemptEncryption must stay false. Sheets already declares that in Info.plist and project.yml."
        )
    print("Export compliance is still ITSAppUsesNonExemptEncryption=false.")


def cmd_export_plist(args: argparse.Namespace) -> None:
    path = Path(args.output)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(export_options_plist())
    # Reject a plist that does not say what we think it says.
    parsed = plistlib.loads(path.read_bytes())
    if parsed.get("manageAppVersionAndBuildNumber") is not False:
        raise ValueError("export plist would let Apple renumber the build")
    if parsed.get("destination") != "upload" or parsed.get("teamID") != TEAM_ID:
        raise ValueError("export plist does not upload for this team")


def cmd_materialize(args: argparse.Namespace) -> None:
    key_id, _issuer = credentials_from_env()
    pem = os.environ.get("ASC_KEY_P8", "")
    path = materialize_api_key(key_id, args.directory, pem, check=True)
    if "PRIVATE" in path or path.endswith(".p8") and "BEGIN" in path:
        raise ValueError("refusing to print the API key")
    print(path)


def cmd_next_patch(args: argparse.Namespace) -> None:
    emit("MARKETING_VERSION", next_patch_version(args.version), r"\d+(\.\d+){0,2}")


def cmd_next_local_build(args: argparse.Namespace) -> None:
    key_id, issuer_id = credentials_from_env()
    version_parts(args.version)
    committed = int(args.committed)
    latest = query_latest(args.key, key_id, issuer_id, args.version)
    emit("LATEST_UPLOADED", latest, r"[0-9]+")
    emit("NEXT_BUILD", max(latest, committed) + 1, r"[1-9][0-9]*")


def cmd_check_local_build(args: argparse.Namespace) -> None:
    key_id, issuer_id = credentials_from_env()
    version_parts(args.version)
    committed = int(args.committed)
    latest = query_latest(args.key, key_id, issuer_id, args.version)
    if committed <= latest:
        nxt = max(latest, committed) + 1
        raise ValueError(
            f"TestFlight already has {args.version} ({latest}). "
            f"Re-run with --bump to upload {args.version} ({nxt})."
        )
    emit("LATEST_UPLOADED", latest, r"[0-9]+")
    emit("BUILD_NUMBER", committed, r"[1-9][0-9]*")


def cmd_plan(args: argparse.Namespace) -> None:
    key_id, issuer_id = credentials_from_env()
    text = Path(args.pbxproj).read_text()
    project_version = read_marketing_version(text)
    committed = read_build_number(text)
    version, build, latest = query_plan(
        args.key,
        key_id,
        issuer_id,
        project_version,
        committed,
        force_version=args.force_version or None,
        at_least_build=args.at_least_build or 0,
    )
    emit("MARKETING_VERSION", version, r"\d+(\.\d+){0,2}")
    emit("BUILD_NUMBER", build, r"[1-9][0-9]*")
    emit("LATEST_UPLOADED", latest, r"[0-9]+")
    emit("COMMITTED_VERSION", project_version, r"\d+(\.\d+){0,2}")
    emit("COMMITTED_BUILD", committed, r"[0-9]+")


def cmd_classify(args: argparse.Namespace) -> None:
    text = Path(args.log).read_text(errors="replace")
    kind = failure_kind(text)
    retry = kind in {"version_closed", "build_taken"} and not cloud_signing_denied(text) and not certificate_limit_reached(text)
    summary = failure_summary(text)
    print(summary, file=sys.stderr)
    if cloud_signing_denied(text):
        print(cloud_signing_message(), file=sys.stderr)
    if certificate_limit_reached(text):
        print(certificate_limit_message(), file=sys.stderr)
    emit("KIND", kind, r"version_closed|build_taken|other")
    emit("RETRY", "true" if retry else "false", r"true|false")


def cmd_redact_log(args: argparse.Namespace) -> None:
    path = Path(args.log)
    if not path.is_file():
        return
    original = path.read_text(errors="replace")
    cleaned = redact(original, secrets_from_env())
    if cleaned != original:
        path.write_text(cleaned)


def _assert_eq(actual, expected, label: str) -> None:
    if actual != expected:
        raise SystemExit(f"{label}: expected {expected!r}, got {actual!r}")


def _self_test() -> None:
    _assert_eq(next_patch_version("1.0"), "1.1", "patch")
    _assert_eq(next_patch_version("1.0.6"), "1.0.7", "three-part patch")
    _assert_eq(compare_versions("1.0", "1.1"), -1, "compare")
    _assert_eq(compare_versions("1.10", "1.2"), 1, "compare numeric")

    _assert_eq(choose_marketing_version("1.0", [("1.0", "PREPARE_FOR_SUBMISSION")]), "1.0", "open")
    _assert_eq(choose_marketing_version("1.0", [("1.0", "READY_FOR_SALE")]), "1.1", "released")
    _assert_eq(choose_marketing_version("1.0", [("1.2", "READY_FOR_SALE")]), "1.3", "project behind live")
    _assert_eq(
        choose_marketing_version("1.0", [("1.0", "READY_FOR_SALE"), ("1.1", "PREPARE_FOR_SUBMISSION")]),
        "1.1",
        "editable version above the live one",
    )
    _assert_eq(choose_marketing_version("1.0", None), "1.0", "unknown catalog")
    _assert_eq(next_build_number(6, 6, True), 7, "sheets 1.0 build 6")
    _assert_eq(next_build_number(8, 6, True), 9, "testflight ahead of git")
    _assert_eq(next_build_number(0, 6, False), 1, "new marketing version starts at 1")
    _assert_eq(next_build_number(2, 6, False), 3, "new version keeps testflight's sequence")

    _assert_eq(failure_kind("The train version '1.0' is closed for new build submissions"), "version_closed", "closed")
    _assert_eq(failure_kind("Redundant Binary Upload"), "build_taken", "redundant")
    _assert_eq(failure_kind("error: Signing failed"), "other", "other")
    if not certificate_limit_reached("The maximum number of certificates has been reached"):
        raise SystemExit("certificate cap was not detected")
    if not cloud_signing_denied("error: exportArchive Cloud signing permission error"):
        raise SystemExit("cloud signing was not detected")
    help_text = certificate_limit_message()
    for needle in ("5UNNTHMF44", "DEV_CERT_P12_BASE64", "DEV_CERT_PASSWORD", "README.md"):
        if needle not in help_text:
            raise SystemExit(f"certificate help missing {needle}")
    if re.search(r"BEGIN |PRIVATE KEY", help_text):
        raise SystemExit("certificate help includes key material")

    pem = "-----BEGIN PRIVATE KEY-----\ndGVzdGtleW1hdGVyaWFsMTIz\n-----END PRIVATE KEY-----\n"
    _assert_eq(decode_asc_p8(pem), pem, "pem")
    _assert_eq(decode_asc_p8(pem.strip()), pem, "pem newline")
    try:
        decode_asc_p8("bm90IGEga2V5")
        raise SystemExit("non-pem key material should have failed")
    except ValueError as exc:
        if "bm90IGEga2V5" in str(exc):
            raise SystemExit("error echoed the secret") from exc
    redacted = redact("token dGVzdGtleW1hdGVyaWFsMTIz end", [pem])
    if "dGVzdGtleW1hdGVyaWFsMTIz" in redacted:
        raise SystemExit("redaction missed the key body")

    project = (
        "\t\tCURRENT_PROJECT_VERSION = 6;\n"
        "\t\tMARKETING_VERSION = 1.0;\n"
        "\t\tCURRENT_PROJECT_VERSION = 6;\n"
        "\t\tMARKETING_VERSION = 1.0;\n"
    )
    _assert_eq(read_marketing_version(project), "1.0", "read version")
    _assert_eq(read_build_number(project), 6, "read build")
    if has_test_targets(project):
        raise SystemExit("fixture project should not have tests")
    if not has_test_targets('productType = "com.apple.product-type.bundle.unit-test";'):
        raise SystemExit("unit-test target was not detected")

    plist = export_options_plist()
    for needle in ("app-store-connect", "automatic", "5UNNTHMF44", "upload", "<false/>"):
        if needle not in plist:
            raise SystemExit(f"plist missing {needle}")
    parsed = plistlib.loads(plist.encode())
    if parsed["manageAppVersionAndBuildNumber"] is not False:
        raise SystemExit("plist would let Apple renumber the upload")

    high = (2**255 + 3).to_bytes(32, "big") + (5).to_bytes(32, "big")
    _assert_eq(der_to_raw(raw_to_der(high)), high, "der high bit")

    with tempfile.TemporaryDirectory() as tmp:
        key_path = os.path.join(tmp, "key.pem")
        pub_path = os.path.join(tmp, "pub.pem")
        subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key_path], check=True)
        pkcs8_path = os.path.join(tmp, "pkcs8.pem")
        subprocess.run(["openssl", "pkcs8", "-topk8", "-nocrypt", "-in", key_path, "-out", pkcs8_path], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["openssl", "ec", "-in", pkcs8_path, "-pubout", "-out", pub_path], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        real_pem = Path(pkcs8_path).read_text()
        message = b"header.payload"
        signature = sign_es256(real_pem, message)
        der_path = os.path.join(tmp, "sig.der")
        Path(der_path).write_bytes(raw_to_der(signature))
        verified = subprocess.run(
            ["openssl", "dgst", "-sha256", "-verify", pub_path, "-signature", der_path],
            input=message,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if verified.returncode != 0:
            raise SystemExit("JWT signature did not verify")
        token = build_asc_jwt(real_pem, "ABC123KEY", "00000000-0000-0000-0000-000000000000", now=1_700_000_000)
        segment = token.split(".")[0]
        padding = "=" * ((4 - len(segment) % 4) % 4)
        header = json.loads(base64.urlsafe_b64decode(segment + padding))
        if header.get("kid") != "ABC123KEY" or header.get("alg") != "ES256":
            raise SystemExit("JWT header lost the key id")
        written = materialize_api_key("ABC123KEY", tmp, real_pem, check=True)
        if (os.stat(written).st_mode & 0o777) != 0o600:
            raise SystemExit("key file mode is not 0600")
        if Path(written).read_text() != decode_asc_p8(real_pem):
            raise SystemExit("written key does not match")

        pages = {
            builds_url("1.0"): {
                "data": [{"attributes": {"version": "2"}}, {"attributes": {"version": "6"}}],
                "links": {"next": API_ROOT + "/v1/builds?page=2"},
            },
            API_ROOT + "/v1/builds?page=2": {
                "data": [{"attributes": {"version": "4"}}],
                "links": {},
            },
            versions_url(): {
                "data": [{"attributes": {"versionString": "1.0", "appStoreState": "PREPARE_FOR_SUBMISSION"}}],
                "links": {},
            },
        }

        def fetch(url: str, token: str) -> dict:
            if token != "token":
                raise AssertionError("unexpected token")
            if url not in pages:
                raise AssertionError(url)
            return pages[url]

        numbers = collect_build_numbers("1.0", "token", fetch)
        _assert_eq(latest_build(numbers), 6, "paginated latest")
        _assert_eq(next_build_number(latest_build(numbers), 6, True), 7, "plan from pages")

    from http.server import BaseHTTPRequestHandler, HTTPServer
    import threading

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):  # noqa: N802
            auth = self.headers.get("Authorization", "")
            if self.path.startswith("/ok"):
                body = b'{"data":[{"attributes":{"version":"6"}}],"links":{}}'
                self.send_response(200)
            else:
                body = f"denied {auth}".encode()
                self.send_response(403)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt: str, *args: object) -> None:
            return

    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        port = server.server_address[1]
        payload = fetch_json(f"http://127.0.0.1:{port}/ok", "supersecrettokenvalue")
        _assert_eq(build_numbers_from_payload(payload), [6], "http 200")
        try:
            fetch_json(f"http://127.0.0.1:{port}/nope", "supersecrettokenvalue")
            raise SystemExit("403 should have failed")
        except RuntimeError as exc:
            if "supersecrettokenvalue" in str(exc):
                raise SystemExit("HTTP error included the API token") from exc
            if "403" not in str(exc):
                raise SystemExit(f"HTTP error lost the status: {exc}") from exc
    finally:
        server.shutdown()

    root = Path(__file__).resolve().parents[1]
    live = (root / "Sheets.xcodeproj" / "project.pbxproj").read_text()
    live_version = read_marketing_version(live)
    live_build = read_build_number(live)
    version_parts(live_version)
    if live_build < 1:
        raise SystemExit("project build number is not positive")
    if has_test_targets(live):
        print("Sheets has test targets.", file=sys.stderr)
    if not encryption_is_false((root / "Sheets" / "Info.plist").read_text()):
        raise SystemExit("Info.plist does not keep export compliance false")
    if not project_yml_encryption_is_false((root / "project.yml").read_text()):
        raise SystemExit("project.yml does not keep export compliance false")

    bounded = Path(__file__).with_name("run_bounded.py")
    result = subprocess.run([sys.executable, str(bounded), "--self-test"], check=False)
    if result.returncode != 0:
        raise SystemExit("run_bounded self-test failed")
    print("testflight_ci ok")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Sheets TestFlight helpers. Secrets stay on stderr-free stdout assignments.")
    sub = parser.add_subparsers(dest="command", required=True)

    self_test = sub.add_parser("self-test")
    self_test.set_defaults(func=lambda _args: _self_test())

    read_project = sub.add_parser("read-project")
    read_project.add_argument("--pbxproj", required=True)
    read_project.set_defaults(func=cmd_read_project)

    has_tests = sub.add_parser("has-tests")
    has_tests.add_argument("--pbxproj", required=True)
    has_tests.set_defaults(func=cmd_has_tests)

    encryption = sub.add_parser("check-encryption")
    encryption.add_argument("--plist", required=True)
    encryption.add_argument("--project-yml", required=True)
    encryption.set_defaults(func=cmd_check_encryption)

    export = sub.add_parser("export-plist")
    export.add_argument("--output", required=True)
    export.set_defaults(func=cmd_export_plist)

    materialize = sub.add_parser("materialize-key")
    materialize.add_argument("--directory", required=True)
    materialize.set_defaults(func=cmd_materialize)

    patch = sub.add_parser("next-patch")
    patch.add_argument("--version", required=True)
    patch.set_defaults(func=cmd_next_patch)

    nxt = sub.add_parser("next-local-build")
    nxt.add_argument("--version", required=True)
    nxt.add_argument("--committed", required=True)
    nxt.add_argument("--key", required=True)
    nxt.set_defaults(func=cmd_next_local_build)

    check = sub.add_parser("check-local-build")
    check.add_argument("--version", required=True)
    check.add_argument("--committed", required=True)
    check.add_argument("--key", required=True)
    check.set_defaults(func=cmd_check_local_build)

    plan = sub.add_parser("plan")
    plan.add_argument("--pbxproj", required=True)
    plan.add_argument("--key", required=True)
    plan.add_argument("--force-version", default="")
    plan.add_argument("--at-least-build", type=int, default=0)
    plan.set_defaults(func=cmd_plan)

    classify = sub.add_parser("classify")
    classify.add_argument("--log", required=True)
    classify.set_defaults(func=cmd_classify)

    redact = sub.add_parser("redact-log")
    redact.add_argument("--log", required=True)
    redact.set_defaults(func=cmd_redact_log)
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        args.func(args)
    except (RuntimeError, ValueError, OSError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
