# Debug commands

This page covers the optional AI-job diagnostics, terrain preview and related Courseplay debugging tools. It describes the beta code containing these commands; older releases may not provide all of them.

Enter commands in the game's developer console. For multiplayer investigations, keep the server and clients on the same Courseplay version and record which instance produced each log.

## Quick reference

| Command | Purpose | Disable / finish | Availability |
| --- | --- | --- | --- |
| `cpAIJobDiagnostics on` | Enable continuous AI-job, task, vehicle and HUD lifecycle tracing. | `cpAIJobDiagnostics off` | SP, host, server and client; local switch |
| `cpAIJobDiagnostics status` | Show whether lifecycle tracing is enabled. | One-time output | Same as above |
| `cpDebugAIJobs` | Print the current AI-job and vehicle assignments without changing them. | One-time output | SP and MP; local instance |
| `cpTerrainDebug` | Toggle the independent terrain preview. | Repeat without arguments | SP only |
| `cpTerrainDebug 20 3` | Enable/rebuild the preview with a 20 m radius and 3 m test width. | `cpTerrainDebug` | SP only |
| `cpToggleDevHelper` | Toggle the broader development overlays. | Repeat the command | On-screen debugging on an instance with a player/view |
| `cpSetPathfinderDebug 1` | Select pathfinder visualization level; supported levels are 0–2. | `cpSetPathfinderDebug 0` | On-screen pathfinder debugging |

The three switches for AI-job tracing, terrain preview and the development helper are independent. Enabling one does not enable the others or all Courseplay debug channels.

## AI-job lifecycle tracing

**Default: disabled when the diagnostic module loads.** Enabling it is not saved and is not synchronized over the network.

```text
cpAIJobDiagnostics status
cpAIJobDiagnostics on
cpAIJobDiagnostics off
```

Without an argument, `cpAIJobDiagnostics` toggles the current state. Use explicit `on` and `off` when collecting logs to avoid switching the wrong way accidentally. Repeated `on` leaves an already enabled session enabled.

When enabled, the additional log messages start with `[CP AI lifecycle]`. They record:

- Start/stop requests and AI-job/task transitions, including failures.
- Vehicle/job/strategy assignments and changed vehicle state snapshots.
- Local and received HUD activity changes.

Vehicle snapshots are checked once per second and only changed snapshots are logged. Re-enabling tracing starts a fresh snapshot session. When disabled, the diagnostic wrappers pass calls straight through; they do not collect snapshots, describe vehicle state or produce lifecycle log entries. Original return values and errors are preserved.

Tracing does not repair or remove jobs. It does not control normal CP debug channels or messages such as `Initial work start` from harvester startup debugging.

### Multiplayer procedure

1. Enable tracing on the server/host and on the affected client, where possible.
2. Reproduce the start, stop, unloader call or HUD problem and note the clock time.
3. Run `cpDebugAIJobs` on the relevant instances while the problem is present.
4. Disable tracing with `cpAIJobDiagnostics off`.
5. Keep the complete server log and affected client log, including the reproduction time, vehicle names and actions performed.

The command is local. Running it on a client does **not** enable tracing on a dedicated server. The server requires its own way to execute the console command; this feature does not add a remote command or network event.

## One-time AI-job audit

```text
cpDebugAIJobs
```

This writes `[AI job audit]` entries containing active jobs, pending removal, vehicle assignments, helper/task information and summary counts. It does not enable continuous tracing and does not change any jobs.

A stopped or waiting vehicle alone is not proof of an abandoned job. Compare the job, task and vehicle state rather than interpreting the summary as an automatic cleanup recommendation.

## Terrain preview — singleplayer only

```text
cpTerrainDebug
cpTerrainDebug 20
cpTerrainDebug 20 3
```

- No arguments: enable the preview using defaults, or disable it if already enabled.
- First argument: radius in metres, clamped to 8–30 m; default 20 m.
- Optional second argument: test width in metres, clamped to 2–8 m. Without an explicit width, the preview uses vehicle width plus a small margin, or a 3 m fallback on foot.
- Supplying numeric arguments enables/rebuilds the preview; it does not toggle it off.

The preview samples the nearby terrain in four directions. Green means all directions passed; yellow means some failed; red means all failed. Outside the known selected work field, a partially blocked cell is also shown in red. Without a known work-field polygon, this extra outside-field classification is unavailable.

This is a terrain approximation using a declared test width, not an exact collision footprint for the articulated vehicle combination. It does not visualize object collisions or enable/disable terrain filtering in actual path searches. The preview remains usable independently of whether that driving filter is enabled in the current beta.

No `cpToggleDevHelper` or CP debug channel is required. Turn the preview off for normal driving/performance comparisons: the preview itself performs terrain-height queries. Multiplayer is explicitly rejected by this command.

## Other visual debugging

`cpToggleDevHelper` enables the broader development overlays and can display substantial amounts of geometry. Some overlays also require the corresponding CP debug channel and vehicle debugging to be active. It is not required for the standalone terrain preview.

`cpSetPathfinderDebug 0`, `1` or `2` sets the shared pathfinder visualization level. Start a relevant path search to inspect its visualization. Do not expect every overlay or a server-only path search to appear on a remote client: these commands do not introduce a network stream for debug geometry.

The bale receiving-line/alignment overlay uses the `DBG_FIND_BALES` channel and vehicle debugging. The additional harvester startup messages use the fieldwork channel. These are existing debug-channel outputs, not additional console switches.

## Scope and maintenance

This is a diagnostic reference, not a list of every developer command. Commands that deliberately raise AI events, change settings, move vehicles or modify game state are outside the normal log-collection procedure. In particular, `cpVehicleOnWorkStartTest`, `cpRaiseAIEvent` and `cpRaiseStateChange` are not read-only audits.

When adding a diagnostic command, document its exact syntax, defaults, how to stop it, SP/MP scope and any state changes here.

Implementation references:

- [Command registration and callbacks](../scripts/dev/ConsoleCommands.lua)
- [Optional lifecycle tracing](../scripts/dev/CpAIJobDiagnostics.lua)
- [One-time AI-job audit](../scripts/specializations/CpAIWorker.lua)
- [Terrain preview and development overlays](../scripts/dev/DevHelper.lua)
- [CP debug-channel handling](../scripts/debug/CpDebug.lua)
