# imageToEPLAN — EPLAN P8 2022

A local Windows application foundation that receives drawing images, maintains engineering jobs, validates a reviewed JSON model, and invokes an EPLAN Electric P8 2022 Add-in to create a new .elk project and .edb database.

## Current limitations

Automatic semantic interpretation of electrical schematics from image pixels is **not implemented**. Native electrical Pin-to-Pin connection creation is also **not implemented**. The first writer supports Circuit pages, symbol-backed functions, text and graphic lines. Empty or unverified models are rejected. Do not treat graphic lines as electrical connections.

## Quick start

1. Install EPLAN Electric P8 2022, Python 3.11+ with py.exe, Git, and the .NET Framework 4.x C# compiler.
2. Double-click RUN.bat. If EPLAN is not running, the launcher attempts to start W3u.exe or Eplan.exe; sign-in/activation/workspace prompts may need manual interaction.
3. On first run choose the EPLAN Bin directory containing Eplan.EplApi.RemoteClientu.dll if prompted.
4. The launcher builds the Bridge and Add-in, connects to EPLAN, verifies Add-in capabilities, starts FastAPI and opens http://127.0.0.1:8787/.
5. Enter the local API token from API_ACCESS.txt, connect to EPLAN, select a Windows folder of drawing photos (or files/ZIP), and create a Job.
6. Complete/review the engineering JSON model, upload it, validate it, and build the new project.

See README_FA.md for detailed Persian instructions.

## Scripts

- RUN.bat — start/build the local application.
- GET_FROM_GIT.bat — safe fast-forward-only pull.
- SEND_TO_GIT.bat — commit and push, while runtime secrets and source images/project archives are guarded.

The local API binds only to 127.0.0.1:8787, and the Bridge binds only to 127.0.0.1:8765. Never expose the Bridge or EPLAN Remote Client ports publicly.
