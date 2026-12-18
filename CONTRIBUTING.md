# Contribute to Lightpress Printer Profiler

A useful change keeps a printmaker’s work reproducible. Someone reopening a project should be able to tell which sheet they measured, which readings built a revision, and which print they used to check it.

## Build locally

Use a Mac running macOS 15 or later with the Xcode Command Line Tools. From the checkout, run

```sh
./script/build_and_run.sh --build
```

The [build script](script/build_and_run.sh) compiles the Swift files directly under `Sources/` for Apple silicon and Intel, combines them with `lipo`, packages the resources, and signs the app locally. You don’t need a signing account. Omit `--build` to open the app with your normal library.

[Install ArgyllCMS](README.md#set-up-argyllcms) separately for color work. **Help → Set Up ArgyllCMS…** lists missing commands. For practice, choose **Settings → Measuring → Simulated instrument** and open **Measure & review** or **Spot Read**. The [instrument capability summary](docs/argyll-reflective-instruments.json) describes model support. A simulator can test a prompt sequence, but only hardware can confirm the instrument’s behavior.

## Trace a chart from design to validation

Three files describe different stages of a chart. A TI1 lists device values. A TI2 maps them to patch positions. A TI3 holds measurements. Printing the same target twice creates two possible sources for a TI3.

```mermaid
flowchart TD
    colors["Patch plan or targen"] --> ti1["TI1 recipes"]
    ti1 --> layout["printtarg"]
    layout --> image["Printable pages"]
    layout --> ti2["TI2 patch reference"]
    image --> print["Physical sheet and print record"]
    print --> read["chartread and instrument"]
    ti2 --> read
    read --> ti3["Raw TI3 readings"]
    ti3 --> roles["Match patches to their roles"]
    roles --> fit["Fitting patches"]
    roles --> reserve["Reserved checks and controls"]
    fit --> build["colprof"]
    build --> icc["ICC revision"]
    icc --> check["Check predicted colors against readings"]
    reserve --> check
    independent["Separate print under the same conditions"] --> check
```

For chart generation, start with `TargetExport.write` in [main.swift](Sources/main.swift). The target folder includes `patch-roles.csv`, `commands.json`, and `generation.log`. For a scan, follow [ChartAcquisition](Sources/ChartAcquisition.swift) from the selected TI2 and print record to the attempt, transcript, and raw TI3.

**Keep the raw data.** A partial attempt can be useful for recovery. A resumed scan needs the original chart, print job, and measurement condition. Build only from eligible measured rows. Preserve the distinction between fits, same-sheet holdouts, printed controls, rereads, and independent checks. When someone explicitly refits with reserved patches, those observations become fitting data for the new revision. See [patch roles](Sources/WorkPatchRoles.swift) and [evidence classification](Sources/WorkPatchEvidence.swift).

## Follow a build into the code

[Explorer](Sources/main.swift) owns the AppKit workspace. `ProfileProject` records the print condition, tool choices, and revision history. `WorkInspector` handles actions on open files. [OpenWork](Sources/WorkStorage.swift) connects those files to their records.

1. Find `buildFromChart` in `Sources/main.swift`. It opens the build dialog for the selected readings.
2. Follow [WorkInspector.runBuild](Sources/WorkRetention.swift) through `OpenWork.patchPlan`. Check scan completion, patch roles, and any calibration or spectral requirements.
3. [CandidateBuild](Sources/WorkJobs.swift) runs on a background queue. It passes an argument array and working directory to `colprof`. Compare `build.json` with `colprof.log` for the arguments, input digests, patch counts, exit status, and output digest.
4. On success, `installCandidate` connects the ICC to its inputs and records. `save` stages the work package. `registerCandidate` reopens it before the workspace uses the revision.

[ArgyllInstallation](Sources/ArgyllInstallation.swift) checks the chosen folder, known locations, and absolute directories on the app’s search path. Finder and Terminal can supply different paths. Use `argyllTool` to resolve executables.

Interactive tools need a pseudoterminal. If a prompt is misidentified, check the [chart reader](Sources/ChartreadReader.swift) or [spot reader](Sources/SpotreadReader.swift). If a recognized prompt sends the wrong key, check the [scan session](Sources/ScanSession.swift) or [spot session](Sources/SpotReadSession.swift). A prompt may span several chunks and have no final newline. Preserve the console fallback and drain the terminal before classifying the result.

## Make failures recoverable

Name the action and the affected project, file or tool. Explain what succeeded, what remains unsaved and what the operator can do next. Keep cancellation separate from failure. During a library scan, leave healthy entries usable and report each unreadable record with its location.

Use [failureDetail and failureAlert](Sources/FailureReporting.swift) while the original error and file URL are available. For a failed file task, use [finishFileError](Sources/BundlePublication.swift) so the Task Log keeps the cause after the sheet closes. Preserve the original ArgyllCMS diagnostic and identify the tool and exit status.

Test with a damaged copy alongside a healthy one. Check the message, confirm the original bytes are unchanged and retry with an intact file. [Task log checks](Sources/TaskJournalVerification.swift) and [project loading checks](Sources/StorageSafetyVerification.swift) have examples.

## Change project storage safely

| Question | Start here |
| --- | --- |
| Where do new files go? | [Workspace locations](Sources/WorkspaceLocations.swift) and [project folders](Sources/ProjectFolders.swift). Changing the default folder must leave existing projects accessible, including older `Readings` packages. See [file import](Sources/ProjectFileImport.swift) for the checks that run before the project saves a file. |
| What identifies a file? | [Import ownership](Sources/ImportOwnership.swift). A local bookmark locates the original. A checksum verifies its contents. Equal bytes can belong to different scans or print runs. |
| What does a project use? | [Project relationships](Sources/ProjectRelationships.swift) and [project inventory](Sources/ProjectInventory.swift). Keep print evidence and tool selections separate from the file browser’s selection. |
| What crosses a project boundary? | [Reuse picker](Sources/ProjectReusePicker.swift) and [reuse plan](Sources/ProjectReuse.swift). Link to the original by default. Give the destination its own occurrences and remap the receipts that refer to them. |
| Who else needs this original? | [Linked file operations](Sources/LinkedFileOperations.swift) and [file removal](Sources/ImportedFileRemoval.swift). Recheck dependencies before destructive changes. A repair affects shared links. A local copy affects one project. |
| Does a local copy still need the old folder? | [Collection](Sources/ProjectCollection.swift) brings external inputs into the project. A [duplicate](Sources/ProjectDuplicate.swift) shares originals. When you transfer a project, check that its saved results can find their inputs after you disconnect the old folder. |
| Can another Mac open the export? | [Portable inputs](Sources/PortableProjectInputs.swift) and [export and restore](Sources/ProjectFolderExport.swift). Check the export with all originals disconnected and a fresh library. Keep local bookmarks out of the export. |

Use disposable projects for migration tests. Try one original across three projects, then remove the intermediate project. Verify that the remaining link still works. Try an unrelated file with the same name, an offline drive, and an interrupted copy. Check both the saved results and each tool’s selections after reopening.

## Change the interface

- Keep destination IDs stable. [Sidebar artwork](Resources/Sidebar/) has light, dark, and monochrome variants. [SidebarIcon](Sources/SidebarIcon.swift) chooses one for the window and selection. Use the individual SVGs. Proof lives inside Profiles. Keep SF Symbols for other actions.
- Exercise wide and compact navigation, keyboard focus, accessible labels, and both appearances. Try a long file name and a missing original. A preview must leave the active project and tool selections alone.
- For tabular data, use `WorkGrid` or `SortableDataTable` in [WorkViews](Sources/WorkViews.swift). Map sorted rows back to source rows. Put a Swatch column before each color group. Sort measurements numerically and identifiers in natural order.
- Compare colors under compatible [measurement conditions](Sources/ProfileBasis.swift). Explain when a conversion requires unavailable spectra. Keep the source pixels, selected output, and each pane’s profile and intent intact through [proof display changes](Sources/WorkColor.swift).

## Test a change

After a local build, check project data without starting the graphical interface.

```sh
"./.build/Lightpress Printer Profiler.app/Contents/MacOS/Lightpress Printer Profiler" \
  --verify --project-data-check --verification-directory "$(mktemp -d)"
```

Choose the smallest check that covers the change. The script prints its temporary verification folder. Inspect the relevant `.log` and `.err` files there. Each check uses disposable preferences, so make ArgyllCMS available through automatic discovery for workflows that need it.

**Window checks can take keyboard focus.** Run them in a graphical session when you can leave the Mac available. For automated checks, send events to the view under test or invoke its target action.

Both `--verify-work` and `--verify-all` check for `profcheck` and the ArgyllCMS F8 illuminant before starting window tests. The script looks for `ref/F8.sp` alongside the installation’s `bin` folder. For a different layout, set `LIGHTPRESS_TEST_F8` to the absolute path of the spectrum file.

| Flag for `./script/build_and_run.sh` | Coverage and fixtures |
| --- | --- |
| `--verify-headless` | Runs safety, project data, Patch Design sources and background checks in one native build. Each uses separate temporary preferences and fixtures. The runner leaves `HOME` unchanged. Requires ArgyllCMS. No windows open. |
| `--verify-project-data` | Checks project registration, transfer, linked files, portable copies and rollback without windows. |
| `--verify-background` | Generation, layout, earlier readings, gamut thumbnails, and proof calculations without windows. A standalone run builds for the current Mac. |
| `--verify-safety` | Headless project, storage, chart, simulated reader, proof, target, profile and color checks. Uses disposable fixtures and the bundled mock scripts. Requires ArgyllCMS. |
| `--verify-project` | Project data followed by a window check of Overview, tool selections, and cross-project reuse. |
| `--verify-home` or `--verify-windows` | Project search and recovery, or workspace and auxiliary window sizing. |
| `--verify` | Project, library, and window checks plus target I/O, profiling, simulated instruments, and recovery after relaunch. Requires ArgyllCMS. |
| `--verify-proof-core` or `--verify-proof` | Proof calculations and saved layouts, or windowed proofing. Set `LIGHTPRESS_VERIFY_ICC` to the absolute path of a readable RGB printer output ICC. |
| `--verify-patch-sources` | Headless checks for patch counts, saved sets, sampling and generated output. |
| `--verify-patch-source-ui` | Patch Design windows at three sizes in light and dark mode. Review the sidebar, color controls, image samples and paper estimates before updating the guide. |
| `--verify-guide` | Printed-sheet walkthrough and project file examples. Uses the same RGB fixture. Review the seven guide images in `Guide`. Keep the `sidebar-*` appearance checks separate from Help. |
| `--verify-work` | Import, build, export, and restore. Set `LIGHTPRESS_WORK_FIXTURES` to the parent of `BC-PuraSmooth` and `Moab-Lasal-Photo-Matte-230`. Set `LIGHTPRESS_V4_FIXTURE` to a v4 printer ICC if the default is unavailable. |
| `--verify-all` | Runs nine suites in one universal build. These cover background, safety, Patch Design sources, proof core, proof windows, Patch Design windows, the general `--verify` workflows, guide and work checks. Requires the fixtures above and a graphical session. |

For a parser change, add an anonymized prompt to `verifyChartreadReader()` in [AcquisitionVerification](Sources/AcquisitionVerification.swift). Exercise it whole and split across input chunks. For a Help change, compare the [searchable topics](Sources/HelpConcepts.swift), [project and target guide](Resources/Help/projects-and-targets.html), [Patch Design guide](Resources/Help/patch-design.html), [printed-sheet guide](Resources/Help/printed-sheet.html), [technical references](Resources/Help/sources.html) and [README](README.md) with the actual controls.

Use sample projects. The window checks produce review captures that may show your account, absolute paths, profile names and logs. Inspect every image before publishing. For a duplicate comparison, keep the same layout for both choices. For validation, match the caption and alternative text to the displayed patch and values for your fixture.

Keep the shared PNGs in [Resources/Help/](Resources/Help/). Reference those files directly in the README and use relative links within Help. Open each guide from the built app’s Help menu, check the full-size links, then check the corresponding GitHub walkthrough. The **Sources…** button in Concepts opens the technical references.

## Send a contribution

During pre-release, start with a [public issue](https://github.com/avi8or/LightpressPrinterProfiler/issues) to coordinate work against the published snapshot. For a patch, branch from the published `main` in your fork and link the change in the issue.

Include the steps, expected result, actual result, and verification command. For a download, give the release tag. For a source build, include `git rev-parse --short HEAD`. The app version alone may be the same for both.

For an instrument report, include macOS and ArgyllCMS versions, model, measurement condition, and whether you used hardware or simulation. Share only the relevant prompt. Remove serial numbers and personal paths. Keep project libraries, ICC profiles, and full operator logs out of public reports.

Retain [Graeme Gill’s credit and the license](README.md#credits-and-license), keep ArgyllCMS a separate installation, and point Help and About to the public project.
