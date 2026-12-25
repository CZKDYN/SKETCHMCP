# TielSketch MCP

**Public source review · 0.9.0rc1 · Windows x64 · SketchUp Desktop 2026**

TielSketch MCP connects a local MCP client to SketchUp Desktop through a Python adapter and a native Ruby extension. Its [47 tools](docs/TOOLS.md) cover inspection, geometry, camera control, managed working copies, architectural modeling, read-only audits and conceptual electrical layouts.

This branch contains a source snapshot for review. No signed extension or release binary is provided. The native extension starts disconnected. Connecting starts a read-only session. Keep real models read-only.

## Review the code

| Area | Entry point |
|---|---|
| MCP stdio, typed tools and response handling | [Python server](src/tielsketch_mcp/server.py) · [Tool registry](src/tielsketch_mcp/tools/__init__.py) |
| Local session and transport | [Adapter connection](src/tielsketch_mcp/connection.py) · [Native bridge](sketchup_extension/tielsketch/bridge.rb) |
| Authorization and operations | [Dispatcher](sketchup_extension/tielsketch/dispatcher.rb) · [Transactions](sketchup_extension/tielsketch/operations.rb) |
| Inspection and pagination | [Model inspector](sketchup_extension/tielsketch/model_inspector.rb) · [Audit reader](sketchup_extension/tielsketch/audit.rb) |
| Input contracts | [Modeling](docs/modeling-schemas.json) · [Audit](docs/audit-schemas.json) · [Electrical](docs/electrical-schemas.json) |

## Run the offline tests

Use Windows x64, CPython 3.12, uv and a standalone x64 Ruby 3.2 interpreter. The tests use isolated environments and simulated host responses. They do not require an editing grant, a SketchUp session or a change to a live client registration.

```powershell
uv sync --locked --python 3.12
$python = (Resolve-Path .\.venv\Scripts\python.exe).Path
$env:TIELSKETCH_TEST_RUBY = (Get-Command ruby.exe -ErrorAction Stop).Source
uv pip check --python $python
& $python -m pytest -q
```

The snapshot includes the Python and Ruby runtime sources, schemas, build helpers and the offline tests that run without external model or layout data. It omits developer history, live test drivers, models, saved layouts, private evidence and packaged releases. The release inventory describes this branch only. Release tooling defaults to private, unsigned builds.

## Safety and review status

See [security and review limits](SECURITY.md) and the [third-party dependency inventory](docs/THIRD_PARTY_NOTICES.md). Check each tool's scope before use. A read-only geometry session can still expose information through requested model facts. Project operations can affect files. Never treat an uncertain response as permission to retry a write. Electrical layouts require professional review.

## Copyright

Copyright © 2026 Sealtiel Raphael M. Molvizar. All rights reserved.

The project license is pending. No open-source license has been applied.
