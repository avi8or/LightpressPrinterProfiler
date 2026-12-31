# Contribute to Lightpress Printer Profiler

Start with one print. Someone reopening a project needs to know which sheet they measured, which readings built a revision, and which print they used to check it. Those relationships matter even when two files have the same name or the same contents.

[Suggest a change](#report-a-problem-or-suggest-a-change) · [Build locally](#build-locally) · [Find the code](#find-the-code) · [Trace a chart](#trace-a-chart-from-design-to-validation) · [Test a change](#test-a-change) · [Update Help](#update-help-and-screenshots) · [Send a contribution](#send-a-contribution)

## Report a problem or suggest a change

You can contribute without building the app. [Search the issues](https://github.com/avi8or/LightpressPrinterProfiler/issues) for the symptom or the control name. Add a new example to an existing issue or [open an issue](https://github.com/avi8or/LightpressPrinterProfiler/issues/new). For a suggestion, describe the printmaking task, where the current workflow gets in the way, and how you’d tell whether the change helped.

For a bug, copy the questions that apply.

```text
What were you trying to print, measure, or compare?
Which build or source commit did you use? Which macOS and ArgyllCMS versions?
What did you start with? Include the file types and whether they were linked or copied.
What steps reproduce the problem? Include the exact command or control label.
What did you expect? What happened instead?
Does it still happen after reopening? What work was saved?
For a reader, which model, mode, and measurement condition? Hardware or simulator?
```

For a download, give the release tag and download date along with the version and build from About. For source, include `git rev-parse HEAD`. Several prerelease snapshots can have the same version number.

**Keep examples small and public-safe.** A recreated six-patch chart or one anonymized instrument prompt often explains more than a full log. Check screenshots, paths, and metadata for account names, serial numbers, client images, and job details. Keep private projects, proprietary profiles, and raw operator logs out of issues, forks, and pull requests. If you can’t share an input, describe its dimensions, channels, and fields.

## Build locally

Use macOS 15 or later. Install the Xcode Command Line Tools or select an Xcode installation with the Swift compiler and macOS SDK. In Terminal, check the toolchain and build from a fresh checkout.

```sh
xcrun swiftc --version
xcrun --show-sdk-path
git clone https://github.com/avi8or/LightpressPrinterProfiler.git
cd LightpressPrinterProfiler
./script/build_and_run.sh --build
```

If you already have a checkout, run just the build command from its root. The last line reports the path to `.build/Lightpress Printer Profiler.app`. Open it in Finder when you’re ready. Running the script without a flag builds and launches the app with your normal library. Use a sample project for experiments.

The [script](script/build_and_run.sh) compiles the Swift files directly inside [Sources](Sources/) as one module, once per architecture. It combines the Apple silicon and Intel executables with `lipo`, stages a new bundle, copies the resources, and signs it locally. No Xcode project, package resolution, or signing account is required. The minimum OS and executable name come from [Info.plist](Resources/Info.plist).

**The build and window checks replace the app bundle in this checkout.** Keep release builds elsewhere. The stand-alone headless checks compile a native test executable in a temporary directory and leave the bundle alone.

[Install ArgyllCMS](README.md#set-up-argyllcms) separately for color work. Choose **Help → Set Up ArgyllCMS…** to inspect the tool folder. For an initial check without hardware, [try Spot Read with the simulator](README.md#practice-without-an-instrument). The [instrument summary](docs/argyll-reflective-instruments.json) describes model capabilities. Only a hardware run can confirm a device’s behavior.

## Find the code

There are three useful starting points.

1. **An action in the main window.** In [main.swift](Sources/main.swift), find `let delegate=Explorer()`, then `applicationDidFinishLaunching`. `Explorer` owns the AppKit workspace, menus, project selection, and navigation. Search for the visible button title and follow its action. A toolbar and a page button can call the same method.
2. **An imported file or secondary window.** Start with `openWork` and [OpenWork](Sources/WorkStorage.swift). [WorkInspector](Sources/WorkInspector.swift) manages an open set of files and its views. Much of its behavior lives in extensions. Search for the method across `Sources/`.
3. **A saved result.** Read `ProfileProject` in [main.swift](Sources/main.swift) and `WorkRecord` and `WorkFile` in [WorkStorage.swift](Sources/WorkStorage.swift). Trace a file ID from the project to a package and then to its actual bytes. [ProjectRelationships](Sources/ProjectRelationships.swift) turns those records into the links shown in the overview.

### Which file owns this behavior?

| Task | Start here | Follow the result into |
| --- | --- | --- |
| Open a project, restore a page, or recover a missing folder | [ProjectLibrary](Sources/ProjectLibrary.swift), [WorkspaceLocations](Sources/WorkspaceLocations.swift) | `openProject`, `navigate` and `saveProject` in [main.swift](Sources/main.swift), [ProjectOverview](Sources/ProjectOverview.swift) |
| Change the printer, paper, or driver notes | [PrinterLibraryStore](Sources/PrinterLibraryStore.swift), `PrinterSetup` in [main.swift](Sources/main.swift) | [PrintJobSnapshot](Sources/PrintJobSnapshot.swift) for settings used on an actual print |
| Fit patches or plan paper | [GenerateWorkspace](Sources/GenerateWorkspace.swift), [PatchBudget](Sources/PatchBudget.swift), [PatchSheetCapacity](Sources/PatchSheetCapacity.swift) | [PrintedPatchLayout](Sources/PrintedPatchLayout.swift), [StoredTargetLayout](Sources/StoredTargetLayout.swift), `TargetExport.write` |
| Add an image or remove duplicates | [PatchSources](Sources/PatchSources.swift), [PatchImageSamples](Sources/PatchImageSamples.swift) | [PatchOutput](Sources/PatchOutput.swift), [PatchDuplicatePlan](Sources/PatchDuplicatePlan.swift), [PatchDuplicateReview](Sources/PatchDuplicateReview.swift) |
| Read a chart or resume a row | [ScanPage](Sources/ScanPage.swift), [ScanSession](Sources/ScanSession.swift) | [ChartAcquisition](Sources/ChartAcquisition.swift), [ProjectScanRecovery](Sources/ProjectScanRecovery.swift), [project chart inputs](Sources/WorkProjectChart.swift) |
| Review an earlier reading or compare samples | [EarlierReadings](Sources/EarlierReadings.swift), [WorkTables](Sources/WorkTables.swift) | [WorkMeasurementDifferences](Sources/WorkMeasurementDifferences.swift), [ReadingComparison](Sources/ReadingComparison.swift) |
| Choose rows and patches | [ProfilePatchEditor](Sources/ProfilePatchEditor.swift), [PrintedPatchLayout](Sources/PrintedPatchLayout.swift) | [WorkProjectChart](Sources/WorkProjectChart.swift), [WorkPatchRoles](Sources/WorkPatchRoles.swift), [JoinedCuts](Sources/JoinedCuts.swift) |
| Build a revision | [PrinterBuildForm](Sources/PrinterBuildForm.swift), [PrinterBuildRecipe](Sources/PrinterBuildRecipe.swift) | [WorkJobs](Sources/WorkJobs.swift), [WorkRetention](Sources/WorkRetention.swift), [ProjectProfiles](Sources/ProjectProfiles.swift) |
| Validate or refine | [WorkPatchEvidence](Sources/WorkPatchEvidence.swift), [WorkEvaluation](Sources/WorkEvaluation.swift) | [RevisionFit](Sources/RevisionFit.swift), [RefineStage](Sources/RefineStage.swift), [SupplementalTarget](Sources/SupplementalTarget.swift) |
| Compare profiles or print a proof | [ProfileLibrary](Sources/ProfileLibrary.swift), [WorkProofComparison](Sources/WorkProofComparison.swift) | [WorkColor](Sources/WorkColor.swift), [WorkProofRecord](Sources/WorkProofRecord.swift), [ProofPrinting](Sources/ProofPrinting.swift) |
| Edit analysis bands or paper white | [ProofShiftRuler](Sources/ProofShiftRuler.swift), [ProofBandEditor](Sources/ProofBandEditor.swift), [PaperWhiteEditor](Sources/PaperWhiteEditor.swift) | [PaperWhiteCorrection](Sources/PaperWhiteCorrection.swift) and [PaperProfileCopy](Sources/PaperProfileCopy.swift) for a separate ICC |
| Read a spot or print a named color | [SpotReadPage](Sources/SpotReadPage.swift), [SpotReadSession](Sources/SpotReadSession.swift) | [SpotOutputs](Sources/SpotOutputs.swift), [WantedColors](Sources/WantedColors.swift), [WantedChart](Sources/WantedChart.swift) |
| Change Help or a setting explanation | [HelpConcepts](Sources/HelpConcepts.swift), `SettingHelp` in [main.swift](Sources/main.swift) | [Help index](Resources/Help/index.html), [shared styles](Resources/Help/guide.css), [manual](README.md) |

### Follow a click without editing anything

Open **Help → Lightpress Printer Profiler Concepts**. Press ⌘F, type “resume a scan”, and expand **Pausing and resuming a scan**. Then find the same path from Terminal.

```sh
git grep -n 'Pausing and resuming a scan' -- Sources
git grep -n -E 'showConcepts|openHelpDocument|HelpGuide.allCases' -- Sources/main.swift
git grep -n -E 'func runBuild|func registerPackage|struct LibraryRegistration' -- Sources
```

The first search finds both the article and the check that exercises it. The second shows how native Help opens a bundled page. The third shows how to find an action that lives outside `main.swift`. The next sections follow a chart through that build path.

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

1. **Design.** The patch budget includes generated colors, added sources, reserved checks, and repeats. A patch’s role and printed position matter even when several patches have the same RGB values. See [patch roles](Sources/WorkPatchRoles.swift).
2. **Generate.** `TargetExport.write` in [main.swift](Sources/main.swift) writes the pages and reference with `patch-roles.csv`, `commands.json`, `generation.log`, and `SHA256SUMS`. Check the whole folder. The last roll cut may have a separate TI2.
3. **Print.** A [print record](Sources/PrintJobSnapshot.swift) associates specific page versions and settings with a physical print. Keep the print identity separate from the chart identity. A matching TI2 alone can’t identify a print run.
4. **Measure.** Follow `startScan` and `runScan` into [ChartAcquisition](Sources/ChartAcquisition.swift). A scan attempt can be partial. Preserve the transcript, original TI3, and accepted rows. Resume with the original chart, print, instrument, measurement condition, and calibration standard. A new reading keeps the earlier attempt.
5. **Choose inputs.** `projectMeasurements` resolves the available charts and readings. `ProjectChart.ToolInputs` and `ProjectMeasurements` in [WorkProjectChart](Sources/WorkProjectChart.swift) let Measure & review, Build profile, Validate, and Refine select different files. A change in one tool must preserve valid choices in the others.
6. **Evaluate.** [Evidence classification](Sources/WorkPatchEvidence.swift) distinguishes fitting data, same-run holdouts, controls, rereads, and independent prints. A refit can consume reserved measurements. They become fitting data for that revision. Check the revision on fresh evidence.

## Follow a build into the code

Try the [damaged row example](Resources/Help/build-options.html#omit). The target has 4,200 patches, 20 are unread, and the operator excludes another 21. With no reserved patches, the fit should contain 4,159 readings.

Build and Measure & review use [the same chart estimates](Sources/WorkMeasurementDifferences.swift). `ChartMatch` pairs each reading with a target patch. `PatchColorColumns.comparisonLab` converts its estimate to D50 Lab before [`workDE00`](Sources/WorkTables.swift) compares it with the measurement. Row means and maxima include omitted readings so operators can review their choices. They skip missing pairs. When testing a sort, check that omitting the highest ΔE00 still removes the original TI3 row.

1. `ProfilePatchReview` in [ProfilePatchEditor](Sources/ProfilePatchEditor.swift) matches TI3 rows to printed locations. `MeasuredSubset` records unread locations. `ProfilePatchSelection` stores deliberate omissions by source row for one reading, with digests for the readings, chart and role manifest. Two patches of the same color can have different roles. Finishing a partial reading changes neither the acquisition record nor the project’s filing status.
2. `Explorer.buildFromChart` in [main.swift](Sources/main.swift) resolves the selected reading. A split target requires compatible readings for every cut. The [build form](Sources/PrinterBuildForm.swift) collects settings for a new profile or a revision of an existing one.
3. `WorkInspector.runBuild` in [WorkRetention](Sources/WorkRetention.swift) snapshots the work and checks the destination. On a background queue, `CandidateBuildRun.prepareMeasurements` calls `OpenWork.patchPlan` in [WorkPatchRoles](Sources/WorkPatchRoles.swift) for a normal fit. Check patch eligibility, subsets, repeats, paper white, calibration, and spectral requirements here.
4. [CandidateBuild](Sources/WorkJobs.swift) filters the fitting rows before averaging repeats and runs ArgyllCMS `colprof` with an argument array and a working directory. Compare `targetCount`, `measuredSubsets`, `omittedPatches` and `fitCount` in `build.json` with the selection. The receipt numbers source rows from 1. `CandidateFitRecord.omittedRows` uses zero-based indices. Use `colprof.log` for the tool’s diagnostics.
5. Back on the main queue, `installCandidate` connects the ICC to its inputs. `save` stages the work package. `registerPackage` uses `LibraryRegistration` to reopen and verify the published files before registering them. A tool exit of zero doesn’t establish that the project saved successfully.
6. Check cancellation, the error path, and reopening. In `revisionView`, each Finder button resolves the file for that row through `revisionSlot`. Test a revision other than the current one. [SavedProfileBuild](Sources/WorkMappingExperiment.swift) follows a mapping variant back to its original build and restores that revision’s omissions. Change the live selection and check that reopening the revision still shows the original count. Verify the earlier revision still works if the write or registration fails. A successful alternative should leave the user’s current revision alone. **Make Current** and [ColorSync installation](Sources/ProfileInstallation.swift) are separate choices.

### How ArgyllCMS runs

[ArgyllInstallation](Sources/ArgyllInstallation.swift) checks the chosen folder, known locations, and absolute directories on the app’s search path. Finder and Terminal can supply different paths. Use `argyllTool` to resolve executables. Look at [TaskProcess](Sources/TaskProcess.swift) for process output and [TaskJournal](Sources/TaskJournal.swift) for progress, cancellation, and the result displayed in the [Task Log](Sources/TaskConsole.swift).

Interactive tools need a pseudoterminal. If a prompt is misidentified, check the [chart reader](Sources/ChartreadReader.swift) or [spot reader](Sources/SpotreadReader.swift). If a recognized prompt sends the wrong key, check the [scan session](Sources/ScanSession.swift) or [spot session](Sources/SpotReadSession.swift). A prompt may span several chunks and have no final newline. Preserve the console fallback and drain the terminal before classifying the result.

### Trace a proof or a spot reading

For a proof, start with `ProfileBrowser` in [ProfileLibrary](Sources/ProfileLibrary.swift). [ProofPair](Sources/WorkProofRecord.swift) stores the artwork and the settings for each side. [ProofPresentation](Sources/WorkProofComparison.swift) controls how the panes appear. Follow [drawing samples](Sources/WorkProofSampling.swift) back to the original pixels and [printing](Sources/ProofPrinting.swift) to the selected output. A position swap must preserve the selected letter. Test with different profiles, a crop, a paper-white adjustment on one side, and a comparison saved and reopened.

For a spot reading, follow a prompt from [SpotreadReader](Sources/SpotreadReader.swift) through [SpotReadSession](Sources/SpotReadSession.swift) to [SpotReadPage](Sources/SpotReadPage.swift). Test two readings, exclude one, and check the average and count. Select a reference and check the destination before saving. A comparison against a chart estimate answers a different question from validation against a profile prediction.

## Make failures recoverable

Name the action and the affected project, file or tool. Explain what succeeded, what remains unsaved and what the operator can do next. Keep cancellation separate from failure. During a library scan, leave healthy entries usable and report each unreadable record with its location.

Use [failureDetail and failureAlert](Sources/FailureReporting.swift) while the original error and file URL are available. For a failed file task, use [finishFileError](Sources/BundlePublication.swift) so the Task Log keeps the cause after the sheet closes. Preserve the original ArgyllCMS diagnostic and identify the tool and exit status.

Test with a damaged copy alongside a healthy one. Check the message, confirm the original bytes are unchanged and retry with an intact file. [Task log checks](Sources/TaskJournalVerification.swift) and [project loading checks](Sources/StorageSafetyVerification.swift) have examples.

## Change project storage safely

A working project uses `project.json` for project metadata. A saved work package has `work.json` and a `Files` directory. A project can also link to originals outside its folder. Use the [folder rules](Sources/ProjectFolders.swift) and [work reader](Sources/WorkStorage.swift) to resolve the actual locations. Avoid deriving identity or ownership from a filename.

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

- Keep destination IDs stable. In [main.swift](Sources/main.swift), check `stages`, `guidedStages`, `workflowSteps`, `WorkflowSidebar`, and `navigate` together. Generate Target groups Target Layout, Patch Design, and Output. The visible order differs from the stored IDs. Check restoration after closing and reopening.
- [Sidebar artwork](Resources/Sidebar/) has light, dark, and monochrome variants. [SidebarIcon](Sources/SidebarIcon.swift) chooses one for the window and selection. Preserve the colored destination icons. Use SF Symbols for other actions.
- The app uses AppKit with SwiftUI hosted inside some windows. For a form, inspect both the hosting boundary and the SwiftUI layout. See [PrinterBuildForm](Sources/PrinterBuildForm.swift) and [ProofControlPlacement](Sources/ProofControlPlacement.swift). Check whether keyboard focus scrolls a field into view.
- Exercise wide and compact navigation, keyboard focus, accessible labels, and both appearances. Try a long file name and a missing original. A preview must leave the active project and tool selections alone.
- For tabular data, use `WorkGrid` or `SortableDataTable` in [WorkViews](Sources/WorkViews.swift). Map sorted rows back to source rows. Put a Swatch column before each color group. Sort measurements numerically and identifiers in natural order.
- Compare colors under compatible [measurement conditions](Sources/ProfileBasis.swift). Explain when a conversion requires unavailable spectra. Keep the source pixels, selected output, and each pane’s profile and intent intact through [proof display changes](Sources/WorkColor.swift).

## Test a change

Choose the narrowest check that exercises the changed behavior. For example, the project-data check builds for the current Mac and runs without opening windows.

```sh
./script/build_and_run.sh --verify-project-data
```

Expect a **Verification output** directory and `Verified project data.` in the output. In that directory, read `check.log` for a standalone headless check. For window checks, read the corresponding `.log` and `.err`. The script checks for a completion message as well as command success. If it reports that a step didn’t complete, find the first failing assertion or tool error in that step’s files.

### How the checks run

The project compiles its verification functions with the app. Find the mode in [build_and_run.sh](script/build_and_run.sh), follow the corresponding argument into [main.swift](Sources/main.swift), then search for the verification function. Some checks live in `main.swift` and others live in `*Verification.swift` files. A standalone headless flag takes the early test path. Window checks run through AppKit and can take keyboard focus.

The headless runner stages the reference data and mock instruments, sets `CFFIXED_USER_HOME` and `TMPDIR` for the child, and leaves `HOME` alone. The app uses a verification preferences suite tied to its run directory. Relaunch checks deliberately reuse the same directory. Keep test fixtures disposable and use the script so those inputs and preferences are set up consistently.

For a bug fix, reproduce the failure with a small example. Check the visible result and the saved state that matters after reopening. For a parser change, add an anonymized prompt to `verifyChartreadReader()` in [AcquisitionVerification](Sources/AcquisitionVerification.swift). Exercise the whole prompt and splits across input chunks. For UI changes, target the view or invoke its action. Compare the resulting screenshots with the behavior you expected.

### Pick a check

| Flag for `./script/build_and_run.sh` | Coverage and fixtures |
| --- | --- |
| `--verify-project-data` | Headless. Project registration, transfer, shared links, portable copies, and rollback. |
| `--verify-patch-sources` | Headless. Counts, saved sets, image sampling, and generated output. |
| `--verify-background` | Headless. Target generation, sheet and roll layout, earlier readings, gamut thumbnails, and proof calculations. |
| `--verify-safety` | Headless. Project storage, charts, simulated readers, proofing, targets, profiles, and color handling. Uses ArgyllCMS and the mock scripts. |
| `--verify-proof-core` | Headless. Proof calculations and saved layouts. Requires `LIGHTPRESS_VERIFY_ICC`. |
| `--verify-headless` | Runs safety, project data, patch sources, and background checks in one native build. Requires ArgyllCMS. Proof core has a separate fixture and flag. |
| `--verify-home` | Project search and recovery windows. |
| `--verify-windows` | Workspace, auxiliary windows, and inspector sizing. |
| `--verify-project` | Project data followed by overview, selection, and cross-project reuse in the UI. |
| `--verify-patch-source-ui` | Patch Design in multiple window sizes and appearances. Inspect the source list, sample review, and paper estimates. |
| `--verify-proof` | Proof windows and comparisons. Requires `LIGHTPRESS_VERIFY_ICC`. |
| `--verify-guide` | Printed-sheet walkthrough and project file examples. Requires `LIGHTPRESS_VERIFY_ICC`. |
| `--verify-work` | Import, build, export, and restoration. Needs the integration datasets and ArgyllCMS tools described below. |
| `--verify` | Broader project and window checks, Help search, target I/O, profiling, simulated instruments, and relaunch. Requires ArgyllCMS. |
| `--verify-all` | Runs nine suites using one universal build. Requires a graphical session, ArgyllCMS, the printer ICC, and integration datasets. Reserve it for a complete integration run. |

### Supply only the fixtures your check needs

Use the [ArgyllCMS setup](README.md#set-up-argyllcms) to check the tools. A verification run has separate preferences, so make the tools available through automatic discovery. A directory selected in your personal app may be absent in a check.

- **Proof and guide.** Set `LIGHTPRESS_VERIFY_ICC` to the absolute path of a readable RGB printer output ICC. A display profile won’t work. For the proof source checks, use a profile built from spectral measurements. With a colorimetric profile, `--verify-proof` reports that it skipped those checks.
- **Work.** Set `LIGHTPRESS_WORK_FIXTURES` to the folder containing `BC-PuraSmooth` and `Moab-Lasal-Photo-Matte-230`. They’re external integration datasets. If you don’t have them, run the relevant focused checks and state what remains untested. The runner checks for `profcheck` and `ref/F8.sp` alongside the tools’ `bin` directory. For another installation layout, set `LIGHTPRESS_TEST_F8` to the absolute path of a readable F8 spectrum.
- **Optional coverage.** The work check creates a temporary RGB v4 profile. Set `LIGHTPRESS_V4_FIXTURE` to exercise an existing v4 printer ICC that supports paper simulation. The script also checks grayscale proof recovery when Adobe’s `BlackWhite.icc` is available.

Replace the example path with your own local fixture. The variable applies only to this invocation.

```sh
LIGHTPRESS_VERIFY_ICC="/absolute/path/to/printer.icc" ./script/build_and_run.sh --verify-proof-core
```

### Troubleshoot a local run

| Symptom | Check first |
| --- | --- |
| `xcrun` cannot find Swift or the macOS SDK | Check `xcode-select -p` and the two `xcrun` commands under [Build locally](#build-locally). |
| A command works in Terminal but Lightpress can’t find it | Check the folder and CPU architecture under **Help → Set Up ArgyllCMS…**. For a check, examine automatic discovery in [ArgyllInstallation](Sources/ArgyllInstallation.swift). |
| A reader waits indefinitely | Inspect the last prompt in the instrument console. Check the selected port, simulator setting, prompt parser, and expected response. The Task Log is read-only. |
| A new result disappears on reopen | Compare `build.json` with the saved `work.json`, the owning `project.json`, and the Task Log. Check registration and the selected project before attempting another build. |
| A verification window never appears | Confirm a graphical login is available and inspect the step’s `.err` file. Start with the matching headless check when one exists. |

## Update Help and screenshots

The [Help index](Resources/Help/index.html) links six introductory guides, eleven detailed workflows, and [technical references](Resources/Help/sources.html). Lightpress opens the pages in the browser. The [build script](script/build_and_run.sh) copies the files immediately inside [Resources/Help](Resources/Help/) into the bundle. Keep HTML, [CSS](Resources/Help/guide.css), PNGs, and practice files there. Use relative links and keep existing section IDs. `LICENSE.txt` resolves to the project license.

1. Reproduce the task in the current app. Check the menu, toolbar, compact layout, and dialog labels. Describe what to do, what result to expect, and how to recover if the task stops. Name the ArgyllCMS command at the step it performs, then explain what Lightpress does with the result. For proofs, distinguish the ColorSync transform from the filters in Lightpress.
2. Update the guide, [native topics](Sources/HelpConcepts.swift), and [manual](README.md) together. For a new guide, add the basename and title to `HelpGuide` and link the page from the index. `mainMenu` lists the top-level guides. The remaining cases appear in **Detailed workflows** in declaration order. Give a `WorkflowHelp` topic the new `guide` value and searchable terms. Add the expected entry and a search that opens the matching disclosure in [`Explorer.verify()`](Sources/main.swift). Keep setting explanations in `SettingHelp`.
3. Use a sample project. `--verify-guide` produces seven walkthrough captures under `Guide` and separate sidebar review images. `--verify-patch-source-ui` writes to `Patch sources`. Capture other pages from the matching build. Review every image at full size, including paths in dialogs and the title bar. Exclude personal data and partial transitions.
4. Match the alt text and caption to the actual input, unit, selected row, and result. For two layouts, hold the medium constant when comparing paper use. Identify simulated or calculated readings. Preserve an original full-size link.
5. Open `Resources/Help/index.html` locally. Follow the links offline, open the full-size images, and try keyboard navigation, narrow windows, and both appearances. Run `./script/build_and_run.sh --build` to check packaging. Open the local app’s Help menu and try a Concepts query. The broader `--verify` check also covers menu order, bundled resources, search, and keyboard access.

### Reproduce a Help example

| Fixture | What to check |
| --- | --- |
| [Blue hour](Resources/Help/blue-hour.png) | Use the original 1,200 × 800 sRGB PNG. The [eight coordinates](Resources/Help/image-target.html#points) include three different pixels with the same RGB. Confirm that duplicate review offers to remove two copies or refill two positions. Resizing or converting the file changes this exercise. |
| [Practice chart](Resources/Help/practice-strips.ti2) | Use the [simulated scan](Resources/Help/scan-recovery.html#practice) in a disposable project. Verify that a short C requests C again, the wrong row at E asks for a decision, and you can save 70 patches and resume G. Both attempts should appear in the session history. |
| [Gamut examples](Resources/Help/proof-warnings.html#try) | Switch through all four ramp views and all four picture views. Compare the full-crop count with the percentage shown by the overlay. Keep the same profiles, image, crop, and proof settings within a sequence. Record the displayed percentages for that run. Select a warning with the keyboard and check that printing the guide includes each caption. |

These fixtures exercise the controls and file handling. A claim about a printer, paper, or reader needs a physical test.

## Send a contribution

**During prerelease, public `main` is a source snapshot.** A later update can replace it with an unrelated root commit. [Open an issue](https://github.com/avi8or/LightpressPrinterProfiler/issues/new) with your proposed change and ask whether a pull request would help. Keep the base commit ID and a copy of your branch. The app version alone cannot identify the source snapshot.

1. Fork [Lightpress Printer Profiler](https://github.com/avi8or/LightpressPrinterProfiler) on GitHub. In the checkout from [Build locally](#build-locally), keep `origin` pointing to the public project and add your fork as `fork`. Replace `YOUR-ACCOUNT` below.
2. Start a topic branch from the current public snapshot. Record the last command’s output for your issue.

```sh
git remote add fork https://github.com/YOUR-ACCOUNT/LightpressPrinterProfiler.git
git fetch origin
git switch -c fix/scan-guidance origin/main
git rev-parse HEAD
```

3. Make one reviewable change, include a regression check when behavior changes, and update any affected instructions. Review the actual files before committing. For a change confined to scan Help, the sequence might look like this.

```sh
git status --short
git diff --check
git add Sources/HelpConcepts.swift Resources/Help/measure-and-build.html
git diff --cached --check
git diff --cached
git commit -m "Explain how to resume a partial scan"
git fetch origin
git merge-base --is-ancestor origin/main HEAD
```

4. If the ancestry check fails, keep your branch and compare the current snapshot with your recorded base. Ask in the issue how to deliver the patch. To carry a small change onto a replacement snapshot, start a new branch at `origin/main`, cherry-pick only your own commits, review the diff, and rerun the affected checks.
5. Once the base matches, push your topic branch to your fork. For the example above, use `git push -u fork fix/scan-guidance`. Link the branch in the issue. When a pull request is agreed, choose `avi8or/LightpressPrinterProfiler` and `main` as the base, and your fork and topic branch as the head. Check **Files changed** before submitting.

### What to include in a pull request

- Link the issue. Give a short title that describes the effect on the user.
- Describe the previous behavior, what changed, and how a reviewer can reproduce the result.
- Include the base commit, macOS and tool versions, commands run, outcomes, and any skipped checks. Distinguish simulated runs from physical prints or instrument tests.
- For UI changes, attach before and after screenshots of the same example. For storage or calculation changes, include an input, expected output, and a recovery or compatibility case.
- Exclude generated bundles, personal libraries, signing material, private fixtures, full logs, and unrelated formatting changes. Keep ArgyllCMS separate and retain [Graeme Gill’s credit and the license](README.md#credits-and-license). Help and About link to the public project.
