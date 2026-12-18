# DatingPro 2.0

An experimental Windows toolkit for inspecting an Android dating-app UI, generating local compatibility reports, and exposing guarded controls to an MCP client. The existing implementation targets Hinge's English Android interface. This is an independent community project and is not affiliated with Hinge or OpenAI.

## Features

- Windows PowerShell helpers for scanning accessibility text and mapping UI controls through ADB.
- MCP server exposing session-scoped tools, profile scanning, supervised comment previews, guarded Like and Skip actions, and stop controls.
- Offline scoring, prompt selection, comment validation, and local CSV/Word reporting.
- Explicit profile identity and UI state checks before actions. A separate, narrowly scoped helper handles the known ordinary-Like offer after a send attempt.
- Configuration via environment variables. No credentials, personal profiles, private prompts or historical reports are included.

## Requirements and limitations

- Windows PowerShell 5.1 and Python 3.12.
- Android SDK Platform Tools (ADB), installed separately.
- An authorized physical Android tablet in portrait orientation with a 1200 × 1920 effective display. The implementation uses fixed scroll coordinates and does not claim support for arbitrary screens or languages.
- An MCP client supporting stdio. An AI service is optional for the offline evaluation utilities, and separate usage limits or charges may apply.

This public release has been tested offline only. UI changes, devices, app versions and accessibility limitations can break the live workflow. Do not run against real accounts unless use is authorized and compliant with the platform's terms. Never bypass access restrictions, send bulk unsolicited messages, or collect personal data without appropriate consent. Prefer supervised use and inspect the device when any result is uncertain. The toolkit cannot verify draft text that is inaccessible to the UI hierarchy. No claim of compatibility with every Hinge version or independent verification of each action is made.

## Install and configure

From a terminal in the repository:

```powershell
python -m venv .venv
.venv\Scripts\python.exe -m pip install -r requirements.txt
Copy-Item examples\config.example.ps1 config.local.ps1
# Edit config.local.ps1 with the locally installed ADB path and authorized device serial.
. .\config.local.ps1
.venv\Scripts\python.exe mcp-server\server.py
```

To configure a stdio MCP client, use the absolute path of the virtual environment's Python interpreter as the command and the absolute path of `mcp-server/server.py` as its argument. Pass the configured environment variables to the MCP process. The server explicitly requires an ADB path and device serial before device access. The server starts in a stopped state. The offline tools do not need an Android connection.

Configuration reference:

| Variable | Purpose |
|---|---|
| DATINGPRO_ADB | Absolute path to adb.exe |
| DATINGPRO_DEVICE | Serial for the single authorized Android device |
| DATINGPRO_ENABLE_AUTOMATIC | Optional explicit opt-in, 1 permits session-scoped automatic actions; defaults off |
| DATINGPRO_MIN_AGE / DATINGPRO_MAX_AGE | Required age bounds for automatic Likes; adult values only |
| DATINGPRO_REQUIRE_MONOGAMY | Optional explicit relationship-structure filter, 1 enables it |

Do not share your configuration, logs, or device captures. Keep them outside Git.

## Offline usage

The evaluation operates on synthetic or appropriately authorized evidence scores supplied by the operator. It does not infer compatibility from photos. Categories A–E are weighted 25/25/20/15/15 with discrete evidence anchors. Decisions are heuristic and should be interpreted as suggestions.

```powershell
python scripts/session_support.py evaluate examples/evaluate.example.json
python -m unittest discover -s tests -v
```

The utility also supports `select`, `judge`, `init`, `append` and `report` commands using JSON input. See the function docstrings and implementation for the exact input schema.

## MCP architecture

The stdio server runs fixed PowerShell commands with bounded timeouts. The scripts collect and parse local ADB UI hierarchies, bind decisions to a scanned profile, and check for state changes. The offline session-report module is independent of the Android scripts. The client must perform contextual judgment and request approval for a supervised preview/send. Unknown state or verification failure requires inspection, without retrying an uncertain send.

For supervised use, call `start_project`, `tablet_connection_test`, `scan_hinge_profile` and `prepare_hinge_priority_like` only with the operator's approval. Inspect the preview on the device before calling `send_hinge_priority_like`. Use `stop_project` at the end or on uncertainty. Direct script calls are implementation/diagnostic tools and do not provide the MCP session controls.

## Privacy and contributing

Generated maps, reports, and logs can contain third-party personal data. They are ignored by Git but remain local on disk. Review file contents and staged changes before every commit. Use synthetic test data for issue reports and pull requests. Report bugs with environment details and redacted traces; never post real profiles or device identifiers.

The project is an initial public release candidate. Contributions, tests, device-independent layout handling, and documentation improvements are welcome.

## License

MIT. See the LICENSE file. Dependencies, Android SDK Platform Tools and Hinge are separate projects with their own terms and licenses.
