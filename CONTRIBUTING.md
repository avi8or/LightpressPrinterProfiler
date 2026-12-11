# Contributor onboarding

Lightpress Printer Profiler helps Mac users make an ICC profile for a particular printer, ink, paper, and set of print settings. The profile describes how that combination reproduces color. Graeme Gill’s ArgyllCMS generates charts, drives measuring instruments, and fits the profile. Lightpress supplies the AppKit interface and keeps the evidence behind each profile revision. Apple ColorSync performs the transforms for on-screen proofing.

## Make your first build

Use a Mac running macOS 15 or later. If you need the Swift compiler and macOS SDK, run `xcode-select --install` to install the Xcode Command Line Tools. Clone the repository, open Terminal in the checkout, and run the project library check.

```sh
./script/build_and_run.sh --verify-home
```

This builds the app and checks the project library in a logged-in graphical session using disposable projects. Look for **Verified project search** in the output. You can do this without a printer or measuring instrument. To launch the app with your normal library, run `./script/build_and_run.sh`. To build the bundle without launching it, use `--build`.

The script compiles the top-level `Sources/*.swift` files with `xcrun swiftc` for Apple silicon and Intel, combines the executables with `lipo`, copies the artwork, Help, and simulator resources, and ad-hoc signs `.build/Lightpress Printer Profiler.app`. A local build uses the Mac’s toolchain and requires no signing account. [Build script](script/build_and_run.sh) · [Bundle settings](Resources/Info.plist)

For profiling, install ArgyllCMS separately and keep its extracted folder together with its reference files. **Help → Set Up ArgyllCMS…** shows which commands the app found. **Choose Folder…** accepts either the extracted folder or its `bin` directory. To try scanning without a meter, select **Settings → Measuring → Simulated instrument**, then open **Measure & review** or **Spot Read**. [ArgyllCMS setup](README.md#set-up-argyllcms) · [Instrument capability summary](docs/argyll-reflective-instruments.json)

## Follow one printed chart

Three ArgyllCMS text files describe different stages of the same chart. A **TI1** says which device values to print. A **TI2** identifies where the patches landed on the sheet. A **TI3** holds the readings. Their relationship matters when someone rescans a sheet or prints a second copy of the same target.

```mermaid
flowchart TD
    recipes["Lightpress patch plan or ArgyllCMS targen"] --> ti1["TI1 patch recipes"]
    ti1 --> layout["printtarg"]
    layout --> image["TIFF to print"]
    layout --> ti2["TI2 chart reference"]
    image --> sheet["Physical sheet and print record"]
    sheet --> read["chartread and measuring instrument"]
    ti2 --> read
    read --> ti3["Raw TI3 readings"]
    ti3 --> select["Lightpress matches patches to their roles"]
    select --> fit["Fit readings"]
    select --> checks["Reserved checks and controls, when present"]
    fit --> build["colprof"]
    build --> profile["Candidate ICC profile"]
```

To debug chart generation, start at `TargetExport.write`. The generated folder pairs the TIFF and TI2 with `patch-roles.csv`, the commands in `commands.json`, and their output in `generation.log`. For a measurement problem, follow `ChartAcquisition` from that TI2 to the scan attempt, transcript, and resulting TI3. [Target export in main.swift](Sources/main.swift) · [Chart acquisition](Sources/ChartAcquisition.swift)

## Follow a Build profile click into the code

`Explorer` is the app delegate and owns the workspace. `ProfileProject` holds the print condition and revision history. `WorkInspector` handles actions on opened files, while `OpenWork` tracks those files and their relationships. Many actions start in `main.swift` and continue in extensions in other files. Try `git grep -n 'func buildFromChart' -- Sources` to find the first call in a project build.

```mermaid
flowchart TD
    click["Explorer.buildFromChart"] --> dialog["WorkInspector.buildDialog"]
    dialog --> run["WorkInspector.runBuild"]
    run --> plan["OpenWork.patchPlan"]
    run --> job["CandidateBuild.init on a background queue"]
    job --> tool["argyllTool resolves colprof"]
    job --> process["CandidateBuildRun.start / wait"]
    process --> cli["Foundation Process runs colprof"]
    run -->|on success| install["WorkInspector.installCandidate"]
    run -->|after installation| save["WorkInspector.save"]
    save --> keep["OpenWork.keep stages the package"]
    save --> register["WorkInspector.registerCandidate reopens it"]
```

`runBuild` checks scan completion and which patches may be used for fitting. `CandidateBuild` creates the working folder, passes an argument array and working directory to the executable, and captures its output in `colprof.log`. For a disputed build, read `build.json` alongside that log. It records the arguments, input digests, patch counts, exit status on completion, and output digest on success. The saved work package ties the candidate to its readings, reference profile, and build records. [Workspace action](Sources/main.swift) · [Build orchestration](Sources/WorkRetention.swift) · [CLI invocation and receipt](Sources/WorkJobs.swift) · [Work packages](Sources/WorkStorage.swift)

**Interactive commands have a different interface.** `chartread` and `spotread` expect a terminal. Their sessions attach a pseudoterminal, pass incoming text to a reader, then use the session state to decide which keys the app can send. A calibration prompt can arrive in several chunks and end without a newline. Preserve the console path for unfamiliar prompts and drain the terminal before classifying the final result. Start with the reader when a prompt is misidentified, and with the session when the right prompt causes the wrong action. [Scan session](Sources/ScanSession.swift) · [Chart reader](Sources/ChartreadReader.swift) · [Spot session](Sources/SpotReadSession.swift) · [Spot reader](Sources/SpotreadReader.swift)

**Tool discovery belongs in one place.** `ArgyllInstallation` checks the saved choice, known installation locations, and absolute directories on the app’s search path. It checks whether the executable can run on this Mac. Use `argyllTool` to resolve a command. A GUI app launched from Finder can have a different search path from your shell. [Installation lookup](Sources/ArgyllInstallation.swift) · [Tool and instrument-port lookup](Sources/WorkJobs.swift)

## Behaviors to preserve

| When changing | What a contributor should check |
| --- | --- |
| Target design, fitting, or validation | Keep the raw measurements and patch identities. A fit uses eligible rows. Keep same-sheet holdouts, printed controls, rereads, and independent prints distinguishable. If a user explicitly refits with reserved rows, record that choice so those rows can no longer count as unseen evidence for that revision. [Patch roles](Sources/WorkPatchRoles.swift) · [Evidence classification](Sources/WorkPatchEvidence.swift) |
| Scanning or simulation | A resumed scan must match its chart, recorded print job, and measurement condition. Keep partial attempts available for recovery. Only completed, measured data can support a project build. Both measuring pages must identify simulated readings and keep them out of measured checks. [Acquisition](Sources/ChartAcquisition.swift) · [Simulator verification](Sources/SimulationVerification.swift) |
| Color calculations and proofing | Compare measurements on a compatible illuminant and observer before reporting ΔE00, the color difference. If a conversion needs spectra and they are missing, preserve the explanation. Keep each proof pane’s profile and rendering intent with that pane. [Measurement basis](Sources/ProfileBasis.swift) · [Color transforms](Sources/WorkColor.swift) · [Proof verification](Sources/WorkProofVerification.swift) |
| Imports, saving, or export | Copy, move, and link have different ownership rules. A move verifies the retained copy before trashing the source. Test an older saved project, move the original inputs out of reach, and reopen a portable export. The restored project should still find its files and connect each revision to its inputs. [Import ownership](Sources/ImportOwnership.swift) · [Project export and restore](Sources/ProjectFolderExport.swift) |
| Workspace or distribution | Exercise the tool with a project and in the **Standalone** workspace. Keep Help and About pointing to the public project, retain Graeme Gill’s credit and the bundled license, and keep ArgyllCMS a separate installation. [Workspace behavior](README.md#finding-your-way-around) · [Credits and license](README.md#credits-and-license) |

## Test a change

The checks live in the app. From a graphical Mac session, run `./script/build_and_run.sh` with one of the following flags. The script prints its temporary verification directory. If a check fails, open the named check’s `.log` and `.err` files there. Verification has its own preferences, so for `--verify`, put ArgyllCMS somewhere the app discovers automatically, such as an extracted Argyll release folder directly inside Applications.

| Flag | What it exercises |
| --- | --- |
| `--verify-home` | Project search, keyboard navigation, and recovery from an unavailable project. |
| `--verify-windows` | Workspace and auxiliary windows, including the inspector at minimum width. |
| `--verify` | Both checks above, plus saving and reopening, layout and target I/O, profiling, and simulated instrument workflows. Uses ArgyllCMS and a system printer ICC by default. |
| `--verify-proof` or `--verify-guide` | Proof pixels or the illustrated printed-sheet walkthrough. Set `LIGHTPRESS_VERIFY_ICC` to the absolute path of a readable RGB printer output ICC. The guide check writes screenshots to the reported `Guide` folder. |
| `--verify-work` | Import, build, restore, and reopen with the two external datasets named in the script. Set `LIGHTPRESS_WORK_FIXTURES` to their parent folder. Set `LIGHTPRESS_V4_FIXTURE` to a v4 printer ICC if the default is unavailable. The script works on temporary copies. |

A first parser fix can be as small as teaching the scan page to recognize one prompt. Add a short, anonymized example to `verifyChartreadReader()`, exercise it whole and split across input chunks, and run `--verify`. For a UI check, send the event to the view under test or invoke its target action directly so the suite can run in the background while someone uses their Mac. [Acquisition checks](Sources/AcquisitionVerification.swift) · [Verification modes](script/build_and_run.sh)

## Send a contribution

An issue with reproduction steps, a correction to the illustrated Help, or a report from an instrument you own is a good first contribution. During pre-release, use the public issue tracker to coordinate changes against the published snapshot. If you have a patch, branch from the published `main` in your fork and link the change in the issue. Name the workflow, what you expected to happen, and which verification command you ran. For a downloaded build, include its release tag. For a build from the public source, include the commit from `git rev-parse --short HEAD`. Both builds can show the same app version. [Public issue tracker](https://github.com/avi8or/LightpressPrinterProfiler/issues)

For an instrument report, include the macOS and ArgyllCMS versions, instrument model, measurement condition, and whether you used hardware or the simulator. Share the shortest relevant prompt with serial numbers and personal paths removed. Keep project libraries, ICC profiles, and full operator logs out of public reports.
