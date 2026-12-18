"""DatingPro2.0's isolated PowerShell MCP server.

Session-scoped automatic actions and supervised previews for the configured Android tablet.
All commands are fixed, scoped to the project, and have bounded runtimes.
"""

from pathlib import Path
import base64
import csv
import json
import os
import re
import subprocess
import threading

from mcp.server.fastmcp import FastMCP

ROOT = Path(__file__).resolve().parent.parent
POWERSHELL = Path(r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe")
ADB = os.environ.get("DATINGPRO_ADB", "")
DEVICE = os.environ.get("DATINGPRO_DEVICE", "")
def _device_settings():
    if not ADB or not Path(ADB).is_file():
        raise RuntimeError("Set DATINGPRO_ADB to the full adb.exe path.")
    if not re.fullmatch(r"[A-Za-z0-9._:-]+", DEVICE):
        raise RuntimeError("Set DATINGPRO_DEVICE to an authorized device serial.")

def _eligible_age(age):
    try:
        minimum = int(os.environ["DATINGPRO_MIN_AGE"])
        maximum = int(os.environ["DATINGPRO_MAX_AGE"])
    except (KeyError, ValueError):
        return False
    return type(age) is int and 18 <= minimum <= age <= maximum <= 120

mcp = FastMCP("DatingPro2.0")
_lock = threading.Lock()
_active = False
_pending = None
_automatic = False
_scan = None


def _powershell(command: str, timeout: int = 20) -> str:
    """Run only commands defined internally by this server."""
    result = subprocess.run(
        [str(POWERSHELL), "-NoLogo", "-NoProfile", "-NonInteractive",
         "-ExecutionPolicy", "RemoteSigned",
         "-Command", "$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); " + command],
        cwd=ROOT, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip()
                           or f"PowerShell exit code {result.returncode}")
    return result.stdout.strip()


def _adb(*args: str) -> str:
    _device_settings()
    result = subprocess.run(
        [str(ADB), "-s", DEVICE, *args], cwd=ROOT,
        capture_output=True, text=True, encoding="utf-8", errors="replace",
        timeout=15, creationflags=subprocess.CREATE_NO_WINDOW,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"ADB exit code {result.returncode}")
    return result.stdout.strip()


def _verify_tablet() -> str:
    if _adb("get-state") != "device":
        raise RuntimeError("The configured configured Android tablet is not authorized and online.")
    windows = _adb("shell", "dumpsys", "window")
    focus = next((line.strip() for line in windows.splitlines()
                  if "mCurrentFocus=" in line), "")
    if not re.search(r"\bco\.hinge\.app/", focus):
        raise RuntimeError("Hinge is not the verified foreground app. No scan performed.")
    return f"configured Android tablet {DEVICE}: connected\nHinge foreground: verified"


@mcp.tool()
def tablet_connection_test() -> str:
    """Check the specified configured Android tablet and foreground Hinge app without scrolling or tapping."""
    with _lock:
        try:
            return _verify_tablet()
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            return f"BLOCKED: {exc}. No profile interaction occurred."


@mcp.tool()
def powershell_test() -> str:
    """Verify that the MCP server can invoke Windows PowerShell in DatingPro2.0."""
    return _powershell("Get-Date -Format 'yyyy-MM-dd HH:mm:ss'; (Get-Location).Path; $PSVersionTable.PSVersion.ToString()")


@mcp.tool()
def start_project(automatic: bool = False) -> str:
    """Use automatic=true only on the operator's explicit START request. Default is supervised."""
    global _active, _automatic, _scan
    with _lock:
        if automatic and os.environ.get("DATINGPRO_ENABLE_AUTOMATIC") != "1":
            return "BLOCKED: automatic actions require explicit operator opt-in via DATINGPRO_ENABLE_AUTOMATIC."
        if _pending:
            return "BLOCKED: unresolved prepared draft."
        if _active and _automatic == automatic:
            return f"Already active. Automatic actions: {_automatic}"
        _automatic = automatic
        _scan = None
        location = _powershell("(Get-Location).Path")
        _active = True
        return f"DatingPro2.0 MCP session started at {location}. Automatic actions: {_automatic}. No device interaction."


@mcp.tool()
def stop_project() -> str:
    """Disable this MCP project session without closing apps or changing files."""
    global _active, _pending, _automatic, _scan
    with _lock:
        _automatic = False
        _scan = None
        _active = False
        _pending = None
        return "DatingPro2.0 MCP session stopped. No device interaction."


@mcp.tool()
def project_status() -> str:
    """Report the project root, PowerShell version, and MCP session state."""
    with _lock:
        state = "active" if _active else "stopped"
        details = _powershell("(Get-Location).Path; $PSVersionTable.PSVersion.ToString()")
        return f"MCP session: {state}\n{details}\nPowerShell launch policy: RemoteSigned (process only)\nconfigured Android tablet: {DEVICE}\nAutomatic actions: {_automatic}. Guarded Like and Skip installed.\nPrepared draft: {'pending human confirmation' if _pending else 'none'}"


@mcp.tool()
def list_project_scripts() -> str:
    """List the existing project's PowerShell script names without executing or editing them."""
    return _powershell("Get-ChildItem -LiteralPath '.\\scripts' -File -Filter '*.ps1' | Select-Object -ExpandProperty Name")


@mcp.tool()
def scan_hinge_profile() -> str:
    """Scan the current configured Android tablet Hinge profile after verifying session, connection and focus. Never likes or skips."""
    global _scan
    with _lock:
        if not _active:
            return "BLOCKED: Start the DatingPro2.0 MCP session first."
        if _pending is not None:
            return "BLOCKED: A prepared draft awaits visual confirmation. Do not scan over it."
        try:
            _scan = None
            verified = _verify_tablet()
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            return f"BLOCKED: {exc}. No scan performed."
        try:
            output = _powershell(r"& '.\scripts\scan_profile.ps1'", timeout=300)
            _scan = _scan_record(output)
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            return f"SCAN STOPPED: {exc}. Profile position may have changed; inspect the live UI before retrying."
        return f"{verified}\n{output}"


@mcp.tool()
def read_latest_profile_map() -> str:
    """Read the latest profile-map CSV in DatingPro2.0 only; never use it as proof of the current UI."""
    files = sorted(
        (p for p in ROOT.glob("profile-map-*.csv")
         if p.is_file() and not p.is_symlink() and p.resolve().parent == ROOT),
        key=lambda p: p.stat().st_mtime, reverse=True,
    )
    if not files:
        return "No profile maps generated in DatingPro2.0 yet."
    latest = files[0]
    with latest.open("r", encoding="utf-8-sig", newline="") as handle:
        rows = list(csv.DictReader(handle))
    return (f"Latest CSV: {latest.name}\nMapping rows: {len(rows)}\n"
            "Historical map only; live UI must be verified before any action.\n"
            + json.dumps(rows, ensure_ascii=False))


def _valid_comment(comment: str) -> bool:
    return bool(re.fullmatch(r"[A-Za-z0-9 ,.!'?:-]{1,200}", comment)) and comment == comment.strip() and "  " not in comment


def _like_script(profile_name: str, prompt_text: str, answer_text: str, comment: str, confirm: bool) -> str:
    # Base64 keeps the user-provided values out of executable PowerShell syntax.
    data = base64.b64encode(json.dumps([profile_name, prompt_text, answer_text, comment], ensure_ascii=False).encode("utf-8")).decode("ascii")
    command = ("$data = ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + data + "'))); "
               + r"& '.\scripts\like.ps1' -ProfileName $data[0] -PromptText $data[1] -AnswerText $data[2] -Comment $data[3]")
    if confirm:
        command += " -ConfirmPrepared"
    return _powershell(command, timeout=180)


@mcp.tool()
def prepare_hinge_priority_like(profile_name: str, prompt_text: str, answer_text: str, comment: str) -> str:
    """After the operator approves the profile and exact comment, prepare the draft on the verified profile. Never sends. Ask the operator to visually verify it."""
    global _pending
    with _lock:
        if _automatic:
            return "BLOCKED: Automatic sessions use send_hinge_priority_like directly."
        if not _active or _pending is not None:
            return "BLOCKED: Start the session and resolve any existing prepared draft first."
        if not all(x.strip() for x in (profile_name, prompt_text, answer_text)) or not _valid_comment(comment):
            return "BLOCKED: Invalid profile, prompt, answer or comment."
        try:
            _verify_tablet()
            output = _like_script(profile_name, prompt_text, answer_text, comment, False)
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            return f"PREVIEW STOPPED: {exc}. Nothing was sent. Inspect the tablet before retrying."
        if "PREVIEW READY - NO LIKE SENT" not in output:
            return "PREVIEW BLOCKED: Expected completion marker missing. Inspect the tablet."
        _pending = (profile_name, prompt_text, answer_text, comment)
        return output


@mcp.tool()
def send_hinge_priority_like(profile_name: str, prompt_text: str, answer_text: str, comment: str,
                             visually_confirmed: bool = False, raw_score: float | None = None,
                             eligible: bool = False) -> str:
    """Automatic mode: after master evaluation supply eligible=true and unrounded score above 50. Supervised mode requires a visually confirmed preview."""
    global _pending, _scan
    with _lock:
        args = (profile_name, prompt_text, answer_text, comment)
        if not _active or not _valid_comment(comment) or not all(x.strip() for x in args):
            return "BLOCKED: inactive or invalid input."
        if _automatic:
            if not _scan or _scan[0] != profile_name or not _eligible_age(_scan[1]):
                return "BLOCKED: fresh matching scan and eligible age required."
            if not eligible or raw_score is None or not 50 < raw_score <= 100:
                return "BLOCKED: eligible evaluation and score above 50 required."
            if f"Prompt: {prompt_text}. Answer: {answer_text}" not in _scan[3]:
                return "BLOCKED: prompt pair absent from current scan."
            labels = _scan[4]
            for key, value in zip(labels, labels[1:]):
                if os.environ.get("DATINGPRO_REQUIRE_MONOGAMY") == "1" and key == "Relationship Type" and re.search(r"non[- ]?monog|polyamor|open relationship", value, re.I):
                    return "BLOCKED: relationship structure."
        elif visually_confirmed is not True or _pending != args:
            return "BLOCKED: matching supervised preview required."
        _pending = _scan = None
        try:
            _verify_tablet()
            if _automatic:
                if not _like_script(*args, False).endswith("PREVIEW READY - NO LIKE SENT."):
                    return "STOP: preview failed. No send attempted."
                _verify_tablet()
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            return f"STOP: no send attempted. {exc}"
        try:
            result = _like_script(*args, True)
            if result.endswith("SEND TAP COMPLETED; PROFILE ADVANCEMENT VERIFIED."):
                return result
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            # Only the specific post-send confirmation error may invoke the
            # separate display-only helper. Never repeat the original Like.
            if isinstance(exc, RuntimeError) and "Hinge may still show a confirmation, Rose, or restriction screen. Check the tablet manually." in str(exc):
                try:
                    _verify_tablet()
                    recovered = _powershell(_args([profile_name]) + r"& '.\scripts\confirm_regular_like.ps1' -ProfileName $data[0]", timeout=60)
                    if recovered.endswith("SEND TAP COMPLETED; PROFILE ADVANCEMENT VERIFIED."):
                        return recovered
                except (OSError, RuntimeError, subprocess.TimeoutExpired) as fallback_error:
                    return f"STOP: Like unconfirmed. Do not repeat. Ordinary Like offer fallback stopped: {fallback_error}"
                return "STOP: Like unconfirmed after ordinary Like offer fallback. Do not repeat."
            return f"STOP: Like unconfirmed. Do not repeat. {exc}"
        return "STOP: Like unconfirmed. Do not repeat."


def _scan_record(output):
    labels = [s.split(" | ", 1)[1].strip() for s in output.splitlines()
              if re.match(r"^\s*\[\d+,\d+\]\[\d+,\d+\] \| ", s)]
    names = {v[5:] for v in labels if v.startswith("Skip ")}
    ages = {int(b) for a, b in zip(labels, labels[1:]) if a == "Age" and re.fullmatch(r"\d{1,3}", b)}
    if len(names) != 1 or len(ages) > 1 or "Combined scan finished." not in output:
        raise RuntimeError("Incomplete or ambiguous profile scan.")
    name = names.pop()
    prompts = [v for v in labels if v.startswith("Prompt: ") and v.count("Prompt:") == 1]
    # Use only the actual hierarchy at the end of the return-to-top pass.
    top_records = [line.partition(": ")[2] for line in output.splitlines()
                   if line.startswith("RETURN_TOP_LABELS_JSON: ")]
    if len(top_records) != 1:
        raise RuntimeError("Missing or ambiguous final top-of-profile capture.")
    try:
        top_labels = json.loads(top_records[0])
    except (ValueError, TypeError) as exc:
        raise RuntimeError("Invalid final top-of-profile capture.") from exc
    if not isinstance(top_labels, list) or not all(isinstance(v, str) for v in top_labels):
        raise RuntimeError("Invalid final top-of-profile labels.")
    top_labels = [v.strip() for v in top_labels]
    if {v[5:] for v in top_labels if v.startswith("Skip ")} != {name}:
        raise RuntimeError("Profile identity changed on return to top.")
    anchor = next((v for v in top_labels if v.startswith("Prompt: ") and v.count("Prompt:") == 1 and v in prompts), None)
    if not anchor:
        anchor = next((v for v in top_labels if v == name + "'s photo" and v in labels), None)
    if not name or not anchor:
        raise RuntimeError("No matching anchor in final top-of-profile capture.")
    return name, next(iter(ages), None), anchor, prompts, labels


def _args(values):
    blob = base64.b64encode(json.dumps(values, ensure_ascii=False).encode("utf-8")).decode("ascii")
    return "$data = ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + blob + "'))); "


@mcp.tool()
def skip_hinge_profile(profile_name: str, age: int | None, reason: str) -> str:
    """Skip once in an authorized session. Supply the exact fresh scan name, age (null if absent), and evaluation reason."""
    global _scan
    with _lock:
        if not _active or not _automatic or _pending or not _scan or not reason.strip() or _scan[:2] != (profile_name, age):
            return "BLOCKED: Need automatic session, matching fresh scan and reason."
        anchor = _scan[2]
        _scan = None
        try:
            _verify_tablet()
            result = _powershell(_args([profile_name, anchor]) + r"& '.\scripts\skip.ps1' -ProfileName $data[0] -Anchor $data[1]", timeout=60)
            if result.strip() == "SKIP CONFIRMED - PROFILE ADVANCED":
                return result
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as exc:
            return f"STOP: Skip unconfirmed. Do not repeat. {exc}"
        return "STOP: Skip unconfirmed. Do not repeat."


if __name__ == "__main__":
    mcp.run(transport="stdio")
