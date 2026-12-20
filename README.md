# Lightpress Printer Profiler

I built Lightpress to use ArgyllCMS with my own printer. It’s a free Mac app for making and checking ICC profiles. Each profile describes how one combination of printer, ink, paper, and driver settings reproduces color.

**You’ll need macOS 15 or later and a separate installation of [ArgyllCMS](#set-up-argyllcms).** To make a profile, you’ll also need a supported measuring instrument. You can [practice without one](#practice-without-an-instrument).

[Build the app](#build-and-run) · [Set up projects](#finding-your-way-around) · [Import a project](#receive-a-project-by-airdrop) · [Make a profile](#profiling-a-print-condition) · [Review duplicates](#review-duplicates-across-sources) · [Follow a job](#follow-a-job-in-the-task-log) · [Share a target](#use-one-target-for-two-papers) · [Check a print](#check-a-profile-against-a-printed-sheet) · [Compare proofs](#comparing-profiles-and-proofs) · [Contribute](CONTRIBUTING.md)

![The Baryta project lists Sheet 02.ti2 under Targets. Its details show a link to the original in Metallic.](Resources/Help/project-overview.png)

## Set up ArgyllCMS

Graeme Gill’s **ArgyllCMS** generates charts, drives the instruments that read them, and builds profiles. You can [support his work](https://www.argyllcms.com/#contribute) to help maintain ArgyllCMS and add instrument support.

Lightpress looks for the tools when it opens. If any are missing, **Settings → ArgyllCMS** lists them.

1. [Download ArgyllCMS for macOS](https://www.argyllcms.com/downloadmac.html). Choose ARM 64-bit for Apple silicon or AMD 64-bit for Intel.
2. Open the archive in Finder. Keep the extracted folder together so the tools can find their reference files. Move the whole folder to Applications or another permanent location. See the [macOS installation instructions](https://www.argyllcms.com/doc/Installing_OSX.html).
3. In **Help → Set Up ArgyllCMS…**, click **Check Again**. If a command is still missing, click **Choose Folder…** and select the extracted folder or its `bin` directory.

Lightpress remembers the folder on this Mac. **Use Automatic Search** clears your choice. Automatic search checks standard Homebrew locations, Argyll release folders directly inside the system and user Applications folders, and absolute directories on the app’s `PATH`. If you use Homebrew, the [argyll-cms formula](https://formulae.brew.sh/formula/argyll-cms) also supplies the tools.

If you moved the tools from another Mac, check that they support this Mac’s processor. Lightpress skips incompatible executables.

## Build and run

Install the Xcode Command Line Tools for the Swift compiler and macOS SDK. In Terminal, go to the repository folder and run

```sh
./script/build_and_run.sh --build
```

The [build script](script/build_and_run.sh) creates `.build/Lightpress Printer Profiler.app` for Apple silicon and Intel. Open the app in Finder. To build and launch it in one step, omit `--build`.

If you downloaded a prerelease, use the Help bundled with that build. This README describes the source in this repository.

## Finding your way around

On first launch, choose where Lightpress should save projects. **Use Default** selects `~/Library/Application Support/Lightpress Printer Profiler/Projects`. Use **Choose Folder…** for another writable local folder outside any project or backup. You can still export to a cloud folder. New projects and Current Work use that folder. Changing it later in **Settings → Workspace** leaves existing projects in place.

<details>
<summary>See the first-launch folder choice</summary>

![First launch shows the default project path, Choose Folder and Use Default. The examples use the sample account Alex.](Resources/Help/workspace.png)

</details>

Click **Project → New Project…** in the toolbar.

Lightpress gives each project a named folder and creates `Targets`, `Measurements`, `Profiles`, and `Validation` folders as needed. Older projects can still have a `Readings` folder. Work you start outside a project appears in **Current Work**.

Use one project for each print condition. You can reuse a saved printer or paper in **Printer setup**. Give each printer its own name, even if two units share a model. Enter the brand under **Paper manufacturer** and the product under **Paper**. **Printers** and **Papers** list the projects that use each record.

- **Projects** lists your projects. Press ⌘F to search by name, printer, paper, or setting. Double-click a row or press Return to resume the page under **Opens in**.
- **Overview** shows the next step for your goal, your print condition, revisions, and history. Choose **Targets**, **Prints**, **Measurements**, **Profiles**, **Validation**, or **Spot Read** to browse that project. Follow **Related items** to trace a check to its inputs or a scan to its print.
- **Library** pages keep the active project open. Click its name in the toolbar to check the print condition, switch projects, or close it. **Profiles** includes Proof.
- **View → Show Task Log** opens [live output for the current job](#follow-a-job-in-the-task-log). Answer instrument prompts in the scan or Spot Read console.
- **Go** lists keyboard shortcuts. Press ⌃⌘S for the sidebar or compact destination menu, ⌥⌘I for the inspector, and ⌥⌘L for the profile list where available. **Actions** lists commands for the page you’re on.

For searchable instructions, open **Help → Lightpress Printer Profiler Concepts** and press ⌘F. Try “workspace”, “duplicates”, “task log” or “resume a scan”. The Help menu includes three illustrated guides that open offline in your browser.

| In the Help menu | On GitHub |
| --- | --- |
| [Set up a project and print a target](Resources/Help/projects-and-targets.html) | [Choose a folder](#finding-your-way-around), [receive a project](#receive-a-project-by-airdrop) and [print a target](#2-generate-and-print) |
| [Add colors to a target](Resources/Help/patch-design.html) | [Sample colors and reuse patches](#add-colors-to-a-target), then [check for duplicates](#review-duplicates-across-sources) |
| [Check a profile against a printed sheet](Resources/Help/printed-sheet.html) | [Match the readings, inspect errors and save a check](#check-a-profile-against-a-printed-sheet) |

GitHub shows the source of each HTML file. Use the walkthroughs here or open the files locally. The **Sources…** button in Concepts opens the [technical references](Resources/Help/sources.html). The screenshots use sample projects and paths.

### Import files

Press ⌘O or choose **File → Import**. Use **Project…** for a complete project folder. To add individual files, check **Import into** and choose an existing project, **New Project**, or **Current Work**.

| Choose | What you’ll need |
| --- | --- |
| **Target…** | The TI2 patch reference. Keep the matching printable pages and any patch roles with it. |
| **Measurements…** | A TI3 measurement file. If several charts match it, choose the one you printed. |
| **Verification Chart and Readings…** | The TI2 followed by its TI3. Choose **Use These Readings** to select the pair in Validate. This reserves the readings for checks. **Allow These Readings in Build…** releases only eligible rows from a complete characterization set. |
| **ICC Profile…** | A printer profile to add as a revision. Use **Add Profiles to Library…** to browse profiles outside a project. |
| **Files or Folder…** | A group of files to inspect. For a folder, review the charts and pages, then choose **Add Files to Library…** to select what to keep. |

For individual inputs, **Copy files into project folder** gives the project its own copy. With the box unchecked, Lightpress links to the original. Keep that file and its drive available. Importing a verification pair keeps the readings out of the fit.

**Where ICC files go.** Profiles you build stay with the project or Current Work. A project revision can also refer to a linked ICC. **Add Profiles to Library…** keeps standalone profiles in a separate library in Application Support, as links or copies. Building, importing and copying a project leave ColorSync alone. In **Profiles**, Control-click a single profile and choose **Install for My Mac** to put a copy in `~/Library/ColorSync/Profiles/Lightpress Printer Profiler` for other applications. **Uninstall Lightpress Copy from My Mac** moves that installed copy to the Trash. If a project links to that file, copy it into the project first.

### Use one target for two papers

Suppose **Metallic** has the chart you want to print on **Baryta**. Keep one set of printable files and record a separate print for each paper.

1. Open **Baryta**. Choose **Project Actions → Add from Another Project…** or use the same command under **Import**.
2. Check that the heading reads **Add to Baryta**. Choose **Metallic** from the **From** menu. Search by name or filter by type. Command-click to select several items.
3. Select the target and check **Included files**. This example links only the patch reference, `Sheet 02.ti2`. Leave **Copy files into project folder** off and click **Add**.
4. In **Overview → Targets**, select the target. **Added from** shows Metallic. The two projects now use the same reference. The scan and profile still belong to Metallic.
5. Print the matching TIFF, PostScript, or EPS pages on Baryta. In **Record print**, enter the mark on your new sheet. Measure it in **Measure & review**.

![Add to Baryta shows Metallic as the source. Sheet 02.ti2 is selected and the copy option is off.](Resources/Help/add-from-project.png)

To start from an item in the source project, select it on Overview and choose **Use in Another Project…**. If the destination already has the item, choose **Show in Project**.

A target includes the printable pages saved with it. Readings include their known target and original print details. A profile keeps its revision and known build inputs. You can use an imported ICC even if its training data is unknown.

**Keep Current Selection** saves readings for later. **Use These Readings** selects them in the named tool. **Measure & review**, **Build profile**, **Validate**, and **Refine** keep their own choices. Readings from a different paper or another conflicting print condition are **Comparison only**. You can compare them in Measure & review. You’ll need matching conditions to build, refine, or verify a profile.

### Find, repair, or collect files

Open **Project Actions → Manage Files…**. Select a file to see where it lives and which projects use it. **Linked** means the project refers to an original elsewhere. **Shared** means several projects use the same file. The original can be inside one of those projects.

![Baryta lists Sheet 02.ti2 as Linked and Shared. Used by lists Baryta and Metallic.](Resources/Help/manage-files.png)

| If you want to… | Choose |
| --- | --- |
| Find the original or inspect its checksum | **Show in Finder** or **File Actions → Get Info**. Use **Show Related Files** to select its companions. |
| Repair a missing link | Reconnect the drive first. Choose **Relink File…** and select the original. If other files moved with it, select **Find other missing files in this folder**. Review the matches and click **Relink**. The repair applies to all projects sharing that original. |
| Reconnect a target folder | Select the folder and choose **Relink Folder…**. Choose the folder that contains the TI2 and its printable pages, then click **Check Folder**. Review which projects use it before you click **Relink**. |
| Keep a changed file | Choose **Add as New Version…**. To use the earlier version, locate a matching backup. Saved results remain available, but Lightpress can’t recreate overwritten files. |
| Keep selected files locally | Select them, choose **File Actions → Copy into Project…**, and review the companions and space required. Only this project switches to the copies. |
| Bring all linked files into this project | Choose **Project Actions → Collect Files into Project…**. Resolve missing files first. Files already in the project stay in place. |
| Stop using an item | Click **Remove…**. Review the related files and saved results. Choose **Remove from Project** to keep the files in Finder. |

If a whole project folder moved, use **Locate project…** in **Projects** or **Locate…** in **Settings → Workspace**. Select the original project folder.

Lightpress checks saved records when it starts, even with no project open. If **Issues** appears in **Projects**, select it and click **Details…** beside a project. The sheet identifies the problem and the path to `project.json`. **Show in Finder** reveals the folder. Reconnect an intact working folder for that project with **Locate Project…**, or restore the original folder from backup and choose **Check Again**. Other projects remain available.

To remove a project from the list, Control-click its row in **Projects** and choose **Remove from Library…**. **Remove from Library** keeps the folder in Finder. **Move to Trash** also removes the folder and its contents. Linked originals elsewhere stay in place. If another project needs files in this folder, collect them in that project first.

### Duplicate, transfer, or export a project

- **Rename…** updates the folder name in Finder and keeps the short project ID.
- **Duplicate Project** creates another project with its own settings and selections. Both projects use the same existing file versions. Future work belongs to the project that creates it.
- **Transfer Project…** in the Projects row menu puts the working project in another folder. Lightpress verifies the copy and leaves the original in place.
- **Export Portable Project…** creates a self-contained folder for another Mac. Your working project keeps its links.

### Receive a project by AirDrop

1. Choose **File → Import → Project…** and select the project folder in Downloads.
2. Check **From** and **Working copy**. If the destination is wrong, cancel and change it in **Settings → Workspace**.
3. Click **Copy into Workspace**. Lightpress copies and verifies the project and leaves the received folder intact. Reopen the working copy from **Projects**.

<details>
<summary>See the source and destination before importing</summary>

![An ordinary Metallic project in Downloads will be copied into the Print Projects workspace. The dialog lists the external files Lightpress will look for.](Resources/Help/copy-project.png)

</details>

If **Open in Place** is available, it continues using the registered folder. Choose **Copy into Workspace** to work from the new location. If another folder with the same project ID is already registered, use **Open Existing Project** or **Locate Original…** to preserve its history.

A native folder can depend on files elsewhere. Import only projects you trust. If required files are unavailable, reconnect the drive or ask the sender for a portable export. On the sending Mac, choose **Project Actions → Export Portable Project…**, review the file count and space estimate, and restore any missing inputs. Send the whole exported folder. On the receiving Mac, reopen the working project and check its pages, readings and profiles before discarding the incoming copy.

When a referenced design file is unavailable, **Import and Relink Later** keeps the rest of the project and lists what you need to locate before generating again. Use **Locate…** in Patch Design, Target Layout or Revise Target. A missing or altered file that belongs inside the received package can still prevent import.

Lightpress checks imported ICC revisions against their saved SHA-256 checksums. For older revisions without a checksum, an export can record only the bytes available at export time.

### Working without a project

Open any tool to start **Current Work**. When you open a project, Lightpress saves that draft separately. Choose **File → Close Project and Resume Work** to return to it. If there’s no draft, the command reads **Close Project**.

**File → Add Current Work to Project…** keeps targets, readings, print records, revisions, checks, and imports together. A new project takes your print settings and patch plan. An existing project keeps its own. If both have proofs, save Current Work as a new project to keep both. Review any differences before adding the files. **Undo Add to Project** is available briefly, until the work changes.

Spot Read keeps a separate session for each project and one for Current Work. Choose **Save Session…** for a separate copy or **Export…** for a spreadsheet.

## Profiling a print condition

### 1. Plan the chart

In **Printer setup**, record the printer, ink, paper, media setting, quality, and driver settings. Open **Generate Target → Target Layout**. If a saved chart appears, click **New Target Draft**.

1. Enter the total in **Patch Design** or **Target Layout**. Both views share the draft. Type `3000` to plan 3,000 patches. A valid number updates the allocation and layout automatically. If the field is empty or the number is below the minimum, the previous valid plan stays intact. Under **Media**, you can also start with a sheet allowance or roll length. Dimensions accept inches and millimeters.
2. Under **Reader**, choose your instrument, holder, pass span, and patch size. Under **Placement**, set scan direction, spacers, order, and labels. Check the preview.
3. In **Patch Design**, choose **ArgyllCMS spread** under **Generator** for general coverage. Try **Lightpress mix** if validation shows larger errors near the surface of the RGB cube, where at least one channel is at its minimum or maximum. Moving **Boundary mix** toward **More on surface** trades interior patches for surface patches.
   To test a change to the boundary mix, select **Include faces, edges and grays** under **Allocation** or **Target Layout → Placement → Validation sampling**. Keep the same measured checks out of both fits. A face or edge describes the RGB values. It needn’t be the edge of the printed gamut.

   Under **Allocation**, set aside patches for validation or print repeats to check consistency. **Scale with total** adjusts both counts. For example, a new 3,000-patch draft with automatic reserves has 2,571 fitting patches, 343 checks and 86 repeats. The 48-patch starter chart lets you try the workflow. For many RGB printers using lookup-table profiles, [ArgyllCMS suggests about 500 to 3,000 patches](https://www.argyllcms.com/doc/targen.html). Check the distinct fitting colors and their coverage before deciding how much paper to use.
4. In **Output**, check each sheet or roll cut. **Files** controls format, TIFF options, calibration, precision, and dithering. **Encoding** covers compatibility, channel encoding, and logging.

<details>
<summary>Compare Patch Design and Target Layout for a 3,000-patch roll</summary>

In this example, both views show the same draft. Patch Design has 2,571 build patches, 343 validation patches and 86 repeats. The two swatch sources overlap. Check the number of distinct build colors and the coverage warning before generating.

![Patch Design shows 3,000 patches across seven cuts. Original swatches and Extra swatches contribute ten each.](Resources/Help/roll-design.png)

In **Target Layout → Media**, choose **Roll · cut sections**. Enter `36` in the inch field for **Width** and check the matching 914.4 mm. **Sheet / cut** sets the length of a full piece. **Shorten to fit** allows a shorter last cut.

![Target Layout shows the same 3,000 patches. The last of seven cuts uses 99 mm of a 914.4 mm roll.](Resources/Help/roll-layout.png)

</details>

#### Add colors to a target

In **Patch Design**, click **Add Source…** beside **Sources** in the right sidebar. Choose **Hide Settings** to enlarge the previews and table. **Show Settings** brings the controls back.

![The chart combines 1,300 generated patches and 100 from Sample ramps.tif. Show patches highlights the samples on the sheet, in the cube and in the table.](Resources/Help/patch-design.png)

- **Image Samples…** opens a file or copies the image, crop and marks from Proof. Mark details with **Point**, **Line** or **Area**. With **Auto** on, enter the total under **Requested**. Auto keeps your marks and fills the remaining places from the crop. Use **Printer RGB** with the profile for your printer and paper, or **Original RGB** to test the file’s channel values.
- **Saved Patch Set…** lets you choose build patches from an earlier target in this project or another one. Click the first row to replace the initial selection, then Command-click each additional row. Check the selected count before clicking **Review Paper Use…**.
- **Custom RGB…** lets you enter several sets of device values.

To add one color, type its values at the top of the **Patch RGB table** or choose **Sliders…**. Use **RGB** for device values, **HSB** to adjust hue, saturation, and brightness, or **Lab (D50)** to convert a color to sRGB. Click **Add Patch…** to review the result.

<details>
<summary>See image samples, saved patches and the color sliders</summary>

**Image Samples** keeps the 18 marked pixels in this crop and adds 14 automatic samples. Change **Requested** or edit the marks before reviewing.

![A point, line and area marked on a color ramp. Auto brings the count to 32 usable samples.](Resources/Help/image-samples.png)

Click **Review samples…** and select a swatch to inspect its values. **Exclude pixel** leaves it out. **Use 32** takes the current set to the paper estimate.

![The teal sample at X 251, Y 151 has source and Original RGB values of 0, 125, 125.](Resources/Help/review-samples.png)

**Saved Patch Set** separates build rows from checks and controls when the earlier chart records their roles.

![A and F are selected in Portrait.ti2. The footer shows two selected build patches.](Resources/Help/saved-patch-set.png)

**Sliders…** shows the numbers the chart will use. A Lab-to-sRGB conversion alone can’t predict a print.

![The Lab sliders show 45.16, 57.34, 46.53 and the resulting device RGB values are 196, 50, 32.](Resources/Help/patch-sliders.png)

</details>

Compare the sheet counts or roll lengths before you choose. Adding patches keeps the existing generated colors. Replacing generated patches keeps the total and recalculates the remaining colors. To find the ones you added, expand **Sources**, select a row, and click **Show patches**.

![Adding 100 samples to 1,400 patches and replacing 100 generated patches both fit on six sheets in this example.](Resources/Help/patch-paper.png)

To keep every RGB value and patch role from an earlier target, choose **Target Layout → Start with → Saved patches…**. Select the target and click **New Layout**. For a split roll, choose either cut to reuse the whole target. Keep both references, `patch-roles.csv` and `SHA256SUMS` together.

For regular targets with build patches, choose **Extend as New Draft…** in **Patch Design** to add colors to a copy. For verification, refinement and diagnostic charts, **New Layout** keeps the patch set and its purpose intact. **Extend** is unavailable for those charts.

#### Review duplicates across sources

In **Patch Design** or **Target Layout**, click **Review Duplicates…**. Compare **Source**, **Role**, **Match** and **Code** within each group. Different RGB values can give the same output code after calibration or rounding. The **Removal** column identifies protected rows, including fixed patches, holdouts, repeat controls and their originals.

Select individual extras or click **Select All Eligible**. To choose which source to keep, select those rows and click **Keep Selected, Mark Others**. There are separate options for matches caused only by encoding and intentional endpoint or `targen` repeats. Removing an extra fitting observation reduces its weight. Keep deliberate repeats if you need them to check variation.

With ten extras selected, choose the outcome and click **Check Layout**.

| Choice | Total patches | Distinct build colors in this example |
| --- | ---: | ---: |
| Reduce total to 2,990 | 2,990 | 2,561 |
| Keep 3,000 with 10 new colors | 3,000 | 2,571 |

<details>
<summary>Compare both choices for the same ten extras</summary>

![Reduce total to 2,990 removes ten occurrences and keeps 2,561 distinct build colors.](Resources/Help/review-duplicates.png)

![Keep 3,000 with 10 new colors fills the freed places with ten unique output codes.](Resources/Help/keep-total.png)

</details>

In the roll example, both choices use seven cuts and 5.44 feet of paper. Review your estimate before clicking **Apply**. Both views update together. Lightpress turns off **Scale with total** to preserve the validation and repeat assignments. Use **Edit → Undo** to restore the earlier draft.

If precision, calibration or generation limits prevent ten unique replacements, the review reports the shortfall and leaves the draft alone. Keep more patches or reduce the total and check again.

For the full walkthrough, open **Help → Add colors to a target**.

<details>
<summary>Patch recipes, row labels, and file names</summary>

- **Profile accuracy** depends on how well the patches cover the colors your printer produces on this paper. To compare two designs, keep the patch count and print settings the same. In **Validate**, check both profiles against the same independent measurements. Compare ΔE00 across the whole chart and for the colors that gave you trouble. Lower values mean closer predictions.
- **RGB cube** links each dot to a patch on the sheet and in the table. Click empty space in the cube view to clear the selection. Drag to rotate without losing the selection.
- For a normal RGB chart, **ArgyllCMS spread** requests one white and one black by default. Running [targen](https://www.argyllcms.com/doc/targen.html) with its own RGB defaults requests four of each. Use **White patches** and **Black patches** in **Patch Recipes…** for extra endpoint observations. Keep deliberate repeats when reviewing duplicates.
- **Gray steps** counts black and white in **ArgyllCMS spread**. Five steps give you three grays between them. In **Lightpress mix**, five steps give you five intermediate grays. Lightpress adds up to four white and four black patches separately.
- **Patch Design → Patch Recipes…** accepts an RGB ICC or print RGB MPP profile for preconditioning. Choose **None** to turn off the default model. Ink-limit calibration can use embedded curves or a CAL file. Output calibration is separate. The `targen` log level runs from 0 for quiet to 2 or higher for more detail.
- **Target Layout → Placement → Order and labels** offers **Lettered rows (A1)**, **Numbered rows (1A)**, and custom Argyll patterns. In **Patch Design**, choose **Printed sheet** to locate a patch on the page or **Strips** to see reading order. Lightpress remembers this choice. **Locations** replaces **Printed sheet** when the TI2 lacks page data.
- **Settings → File Names** previews names for each output. A chart-reading pattern can include the selected print. Without a project, the preview uses sample values. Previewing leaves the next sequence number available.

</details>

### 2. Generate and print

Choose **Generate Targets…**. **Generate in Project** writes to the project’s Targets folder. **Choose Folder…** lets you pick another location. Keep the folder together, including the printable pages, TI2, and `patch-roles.csv`. For an interrupted cloud export, use **Settings → Workspace → Pending Exports…** to retry or reveal the local files.

**Print at actual size with color correction off in both the printing app and the driver.** The printer must receive the device values on the chart. Mark the sheet so you can recognize it later.

In **Record print**, check the files you printed and enter the sheet mark. Choose **Other Files…** for substitutes or **Not recorded** if the files are unknown. Click **Record printed job**. For another print, choose **New printed job**. Use **Save changes** to correct the mark or supply missing details.

**Does a 36-inch project show A3?** Check the selected export in **Saved Targets**. The editable draft and an earlier target can use different paper. If there’s no saved draft, Lightpress can recover paper, reader and placement from the selected target’s verified settings. Use **New Layout from This Target** to reuse the printed patches and calibration. If a loose TI2 lacks paper information, choose the actual **Media feed** and dimensions before making a new layout.

**Revise Target…** starts from an earlier chart. When generating, choose **Revision** to keep it with the original or **New target** for a separate history. **Change Grouping…** reorganizes that history without moving files or changing earlier prints.

#### Follow a job in the Task Log

The status bar shows the current stage, elapsed time and progress when available. Click **Task Log…** or choose **View → Show Task Log** to see live output for target generation, profile builds and other jobs. Some stages only report their name.

![Task Log shows ArgyllCMS targen finishing 96 patch values for Metallic study while the target job is still running.](Resources/Help/task-log.png)

In this small example, `targen` has finished choosing the device values. Lightpress still has to render the pages with `printtarg`, save the files and add the target to the project. Wait for the saved location before printing.

- Choose a recent job to inspect it. Click **Current** to return to live output. **Cancel Task** appears while it’s safe to stop.
- If Lightpress skips an import, choose the import task to see which files it couldn’t read and why. For a failed automatic save, keep the project open, check the reported folder, then choose **Retry Save** from the project menu.
- If generation fails, choose **Show Task Log** in the alert. If the files were saved but registration failed, check the reported location before generating again.
- **Save Full Log…** includes earlier lines that may have scrolled out of view. Check personal paths and filenames before sharing the transcript.
- The Task Log is read-only. Answer instrument prompts in the scan or **Spot Read** console.

### 3. Measure the sheet

In **Measure & review**, choose the TI2 and **Actions → Scan Chart…**. Select the print and measurement condition, then follow the prompts. The chart marks completed rows. **Console** keeps the instrument messages.

- To retry a row, press Space. **Use Anyway** accepts a doubtful reading. Set retry limits in **Settings → Measuring**.
- **Finish…** saves completed rows. Choose **Continue Scanning…** for the same sheet, instrument, measurement condition and calibration standard. If any of these changed, start a new scan. **Calibrate…** saves progress before recalibration. **Stop Scan** discards the rows read since you started or resumed.
- Start a new set for a different print. **Session history** keeps earlier attempts. To recheck one patch, Control-click it and choose the Spot Read action.

In **Overview → Measurements**, look at **Origin**. **Recorded** means the scan identifies a print. **Confirmed** means someone identified it later. **Suggested** means the layout matches a possible print. **Unknown** means the print hasn’t been identified. Use **Identify Print…** to confirm a match or **Print unknown** to clear a mistake. **Record print → Print Actions** lists both acquired and confirmed readings for that print.

### 4. Build a revision

Open **Build profile** and check the chart and readings. Use a complete set measured with an instrument. For a roll with a shorter final cut, choose **Build from all cuts…**.

Choose quality and the Lab or XYZ profile connection space. Device channels come from the readings. Search **All Argyll options** by name or command flag. **Command preview** shows what will run. **Show field** takes you to a setting that needs attention.

**Keep each fitting observation, including repeats** preserves the frequency of repeated recipes. When available, **Average repeats** combines observations for the same fitting color. **Refit all** can include previously withheld measurements in a new revision. Use a fresh test set to check that revision. When you use spectra, check the selected illuminant and observer. A spectral calculation can differ from the instrument’s recorded Lab or XYZ values.

The Adobe RGB (1998) baseline supports perceptual and relative colorimetric rendering in one ICC. Depending on your inputs, you can also adjust viewing conditions, black generation, and gamut mapping. With a source ICC and perceptual and saturation mapping, leave **ICC compression (%)** blank for the full source gamut. A percentage alone doesn’t guarantee that ArgyllCMS will change a table.

Click **Build profile**. When the build finishes, **Profiles** selects the revision. **Install for My Mac** makes a user ColorSync copy.

## Check a profile against a printed sheet

A fit shows how closely the profile reproduces the readings used to build it. To test another run, print and measure a separate chart under the same conditions. Use **Validate → New Verification Chart…** to make one. Test patches check predictions. Repeated values help compare print runs.

The screenshots below use calculated readings. Open **Help → Check a profile against a printed sheet** in Lightpress for the illustrated guide.

1. In **Validate**, choose the chart, readings, and profile revision. Click **Validate Profile**.

   ![Validate pairs Sheet 02.ti2 with six readings in Sheet 02.ti3 and revision 1 of the printer profile.](Resources/Help/select-sheet.png)

2. In **Profiles → Readings**, check the profile revision and the readings filename. Choose **Record Source for A…** and identify how this sheet relates to the build sheet. Choose a separate print run only if the print and measurement conditions match. Enter the job reference. If you can’t identify the sheet, leave the source unrecorded.

   ![The operator reports a separate run under the same condition and enters Metallic · sheet 02 as the job reference.](Resources/Help/record-source.png)

3. Sort the ΔE00 column with the largest errors first. Select a patch, find its position on the sheet, and compare measured and predicted Lab. A smaller ΔE00 means a closer match. Read the group label before comparing medians. Fitting patches, holdouts from the same sheet, and independent checks answer different questions.

   ![Patch A3 has the largest difference, 3.783 ΔE00. Measured lightness is 46.9 and predicted lightness is 42.9.](Resources/Help/inspect-patch.png)

   Here, A3 is lighter than predicted. On a real print, inspect that patch for a smudge or a missed reading. The example identifies a separate run from the operator’s report. The measurement conditions are unknown, so check the records before comparing results.

   For two RGB profiles, sort **Outside both fits** to find measurements at printer values unseen by either fit. Zero checks in a region leave its accuracy unknown. Equal RGB values can print with a tint. **Predicted C*ab < 5** counts predictions near the neutral axis for each profile, regardless of the RGB values.

4. Choose **Save Check…** beside the results, or **Save New Check…** to keep a recalculation. After a project check saves, **Show in History** opens its entry. When a check predates saved input fingerprints, its original entry stays in History. Save the recalculation to keep a dated result for the current inputs. In **Overview → Validation**, follow **Related items** to either input or choose **Open Saved Check**. For **Keep a profile in check**, save an independent check of the current revision to complete the goal.

   ![Metallic shows one saved entry in Validation and all three required steps completed for Keep a profile in check.](Resources/Help/saved-check.png)

## Comparing chart readings

In **Measure & review**, check the reference named in the ΔE00 column. The default is a matching earlier scan, then a verified chart estimate when available. **Compare with → sRGB swatch** interprets the same numbers as sRGB. Use that to check an sRGB expectation. Printer device values alone don’t specify the expected Lab color. Choose **Nothing** for readings alone.

**Show repeat pairs** lists the largest spread for each repeated device value. **Show all readings** returns to the selected patch. **Color patches** toggles swatches. **Copy values** copies the source precision and headings.

Choose a baseline under **Compare with** or open **Reading Actions → Compare Reading Sets…** for several sets. Match the print and measurement conditions before drawing conclusions. A comparison can include readings from another project without changing your build inputs.

<details>
<summary>File formats and matching rules</summary>

**Other Readings…** accepts printer TI3 files, single-condition CGATS text, CSV, and TSV. Include a patch ID, device R, G, B, and measured Lab or XYZ. Use relative XYZ with white Y = 100. Confirm the RGB scale if units are missing. An unspecified illuminant and observer default to D50 and 2°. For generic Lab data, confirm which white the instrument used to calculate Lab. This can differ from the illuminant. If unsure, supply the original XYZ values. Lightpress compares D65-relative Lab through XYZ and keeps the original columns. Use a measured printer TI3 to build a profile.

With the same recorded chart, Lightpress matches patch IDs and device values. Across charts, it uses delivered device codes when both precisions are known. Otherwise it uses approximate groups at 0.1% per channel. When several distinct recipes round to the same group, only unambiguous matches contribute. Repeated recipes contribute mean Lab. Check the number of matched patches alongside the median and maximum ΔE00. The 95th percentile appears for 20 or more matches.

</details>

## Checking readings and refining a profile

In **Refine**, choose the revision and its original measurements. For an imported RGB profile, use embedded measurements when available or choose the original TI3. Confirm that the file actually supplied the fit and review any conflicting check history. A session reference needs the original file. Use a project copy to retain it with the profile. Check errors in shadows, highlights, neutrals, near-neutrals, and the six hue groups. When no held-out or independent readings are available, these figures describe the fit.

For a problem in a photograph, choose **Refine → Patches from an Image…**. In Proof, mark at least two points and choose **Inspect Sample Predictions…**. Check the profile and click **Design diagnostic strip…**. Choose **Diagnostic strip** to check predictions or **Local characterization** to include repeats from the original chart. Click **Make Chart…**. Print with color correction off and measure the strip before combining local characterization readings with the originals in Refine.

To focus on a range of colors, such as shadows or near-neutrals, use a refinement chart.

1. Add patches where the errors matter to your prints. Reserve **Repeat patches** to compare runs and **Fresh check patches** to test the revision.
2. Choose **New Refinement Chart…**. Record and measure the new print.
3. Return to **Refine**. Check the measurement conditions and the repeat patches. Compare the current profile’s median error on new patches with the error on its fitting patches.
4. Choose **Build Refined Profile…** to combine the two rounds in another revision. Test it with colors left out of both fits.

**Mapping Variant…** in **Build profile** reuses the fitted measurements, paper surface and colorimetric settings. A new source can affect both perceptual and saturation mapping. Start from a saved build with its original fit, an Adobe RGB, sRGB or custom ICC mapping reference and no image gamut. Select a new source ICC, or use a tagged TIFF or JPEG when the baseline allows it. Image mapping requires compatible viewing conditions and lookups, with ICC compression left blank. ArgyllCMS `tiffgamut` and `colprof` use the same mapping space and viewing conditions.

## Comparing profiles and proofs

Open **Profiles** to inspect one profile or **Compare profiles** to choose A and B. **Project Actions → Compare Revisions** starts with project profiles. Opening two ICC files together goes to Proof.

| View | What to look for |
| --- | --- |
| **Gamut** | Move **Lightness slice** to compare the a\* and b\* outline. Use **Choose second profile…** to add another. |
| **3D** | Drag to orbit. Adjust visibility, solid or wireframe style, color, and opacity for each profile. **Difference** shows where one gamut falls short of or extends beyond the reference. The volume estimate uses convex outlines, which fill in dents. |
| **Analysis** | Check paper white, black point and embedded measurements. Turn on **Estimate gamut volume** for a sampled estimate of color range and overlap. Use independent measurements to check accuracy. **Neutral axis → Gray ramp values** lists the 33 steps. |
| **Proof** | Preview artwork through a printer profile on your display. Compare papers or compare intents on the same paper. |

### Set up the comparison

In **Profiles → Proof**, click **Choose Image…**. Check the source profile in the header. Use the filename menu for reference ramps or **Proof → Crop Image…** to set the crop.

Choose a printer profile, rendering intent, black point compensation, and **Simulate Paper** for each side. **Simulate Paper** previews paper white and black on screen. Click **A** or **B** to choose the print output. Verify the letter and profile beside Print.

**Side by side** can lock zoom and pan. Drag the divider in **Split** or adjust opacity in **Overlay**. **Single** follows the selected output. **Swap positions** moves the proofs while keeping their letters. **Swap A and B** exchanges their settings.

In **Settings → Proof → Profile controls**, choose **Above artwork** or **In inspector**. Hiding the inspector returns the controls above the image. Saved comparisons reopen with their own framing, drawings, output, and analysis settings. To inspect stored project proof assets, use **View → Proof layout → Review Proof Storage…**. Save the pair to keep your print IDs, preset and observations when prompted.

### Inspect details and sample colors

Use **Inspect** to select a detail and **Pin Detail** to keep it. With the canvas focused, hold H to hide analysis or Space to see the original. Pins stay separate from target samples.

- **Auto** adds up to 24 sample points from the image or crop. Control-click to choose 12, 24, 48, or 96. Undo removes the batch.
- Use **Point** for a small detail. Hold to preview the pixel values, then release to place it. **Line** includes both ends. **Area** samples the center of each grid cell. Overlapping samples of the same pixel count once.
- Use **Pan** to move drawings, drag handles to resize, or choose **Selection → Edit coordinates…**. Arrow keys nudge the selection. Escape deselects it.
- **Review samples and target…** shows the source channels and patch order. **Create Target from Samples** opens a separate draft in **Target Layout**. A chart made solely of these samples preserves repeated pixels as diagnostics and excludes their readings from profile fitting. To add the selection to your current draft, choose **Patch Design → Add Source… → Image Samples… → Use Proof Image**. Fully transparent pixels are skipped. Lightpress asks before converting grayscale or CMYK artwork to sRGB.

### Read the color bands

In **Color Analysis**, **Predicted color shift** compares the preview with the source relative to paper white. The initial cutoff is ≥ 5 ΔE00. Drag a divider to move it. Click it to set the cutoff. Click a band to isolate it, then click outside to clear it. **Shown on A** and **Shown on B** reflect the visible filters. The **Image** inspector reports the full crop.

Unlink the dividers to set different cutoffs. **Use A dividers for both** copies A’s boundaries and cutoff to B while preserving B’s colors. Control-click a band to edit it. **Colors…** saves colors and opacity. With the bar focused, use ↑ or ↓ to select a divider, ← or → to move it, Space to set the cutoff, Return to isolate a band, E to edit, and Escape to clear.

**Difference between A and B** compares matching pixels (> 2 ΔE\*ab by default). **Transform round-trip error** uses the selected profile (> 3 ΔE\*ab by default). **Gamut Analysis** shows profile flags. A larger flagged area alone can’t tell you which print you’ll prefer.

### Check predictions and print

**Inspect Sample Predictions…** shows predictions for the selected points. Select a line to compare neighboring points and crops. Predictions and independent readings use absolute D50. **Record Printed Results…** asks which print you evaluated for A and B. Select the matching Lightpress submission or converted TIFF export for each side. For an external conversion, record the application’s color management module, rendering intent and black point compensation. A successful submission confirms the queue accepted the job. Confirm the physical prints separately. When the methods differ, the results can’t isolate rendering intent.

**Print A…**, **Print B…**, or **File → Print…** prints the selected output without drawings, pins, or overlays. On a supported device-RGB queue, Lightpress converts the full-resolution crop with the selected ICC, intent, and compensation. **Export Print Package…** includes the artwork, destination profile, crop, and instructions. **Export Selected Proof Package…** keeps one side of a comparison.

**Preview Test Sheets…** is experimental. For tagged artwork and compatible RGB printer profiles, it arranges pinned details at final print scale. Export one draft per condition. Verify dimensions and color on the intended printer before relying on it. To review, enter independent absolute D50 Lab measurements in a copy of `Readings.tsv`, mark measured rows `yes` under Independent, then choose **Review Test Sheet…**. Match **Mode** (M0–M3), **Observer** (such as `1931_2`) and **Backing** (white, black or self). **Merge TSV…** adds readings for the same impression. **New Print…** starts a reprint. Judge prediction errors, repeat variation and visual approval separately. Keep the `Review-*.json` files with their sheet. If you review copies separately, preserve each folder. Lightpress checks the saved sequence and warns when two edits compete for the same place.

## Reading single colors

1. In **Spot Read → Surface**, set optical brighteners and texture. Check the suggested measurement condition and reading count. For other modes, open **Session Options…**. Reconnect after changing modes.
2. Click **Connect**. Follow calibration prompts. Click **Read**, press Space, or use the instrument button. **Console** shows the instrument’s messages and accepts answers. **View → Show Task Log** shows read-only job output across tools.
3. With no patch selected, **Readings per sample** controls when averaging starts a new sample. Click **New Sample** to start one early. For a selected patch or wanted color, repeated readings under the same condition share an average. Clear **Use** to exclude a reading without deleting it.
4. Choose **Compare Readings…** for the displayed average or **Use as Baseline** for one reading. Save a comparison to reopen it or export CSV for a spreadsheet.

For a chart baseline, choose project readings or **Other Readings…** under **Compare with**. Select a patch and measure it. **Assign to Closest Patch** moves only the latest reading. Different measurement conditions keep separate averages.

**Save to Project** stores a check in the baseline’s project or the measured session in the open project when there’s no reference. Spot Read also saves the session on this Mac. **Actions → New Session…** starts over.

### Compare a print with a wanted color

Choose **Compare with → Wanted Colors**. Enter a name, Lab values, and the measurement condition if the artist provided one. **Use Reading** takes the latest sample average and its condition. Editing the values clears that condition. Measure the print to see both colors and ΔE00. **Assign to Closest Wanted Color** moves only the latest reading.

### Print and measure a wanted colors chart

Choose **Actions → New Chart from Wanted Colors…** and select an RGB printer profile. ArgyllCMS `xicclu` uses absolute colorimetric intent to estimate printer RGB values. Colors outside the gamut can still differ from your request.

Choose **Lay Out Chart…**. Print at actual size with color correction off in both the app and driver. Applying the profile again changes the patch values. Measure each named patch in Spot Read. To return later, choose **Compare with → Wanted Colors Chart…** and select its folder. If several projects share that folder, choose the project for the check. Check the destination before saving. If a Spot CSV is missing or changed, use **Locate…** to restore the original. Lightpress keeps a same-named replacement and saves the verified recovery beside it. Use **Refine** to add fitting patches to a profile.

### Compare file RGB values

In the same dialog, choose **Compare file RGB values (0–255)** and set the image’s RGB space, rendering intent, and black point compensation. **Nearest RGB** shows the closest predicted values found in Lab space. Enter your own RGB values under **Your RGB for** to compare the predicted print with the wanted color.

## Practice without an instrument

Choose **Settings → Measuring → Simulated instrument** and open **Measure & review** or **Spot Read**. Simulated scans can stay in the project for practice. They can’t build profiles or supply saved checks. Simulated spot readings can’t be saved to a project. Choose **Off** before measuring a real print.

The [instrument capability summary](docs/argyll-reflective-instruments.json) covers ArgyllCMS 3.5.0. The simulator exercises the interface. It can’t confirm how a particular instrument behaves.

## Verification

See the [contributor guide](CONTRIBUTING.md#test-a-change) for the headless project check, window checks, fixture requirements, and screenshot workflow.

## Credits and license

Graeme Gill created [ArgyllCMS](https://www.argyllcms.com/). His [documentation](https://www.argyllcms.com/doc/ArgyllDoc.html) covers the tools and their options.

Lightpress Studios built this independent Mac interface, the project and revision history, patch allocation and Lightpress mix, the links between print records and scans, and the proofing tools. ArgyllCMS provides [targen](https://www.argyllcms.com/doc/targen.html), [printtarg](https://www.argyllcms.com/doc/printtarg.html), [chartread](https://www.argyllcms.com/doc/chartread.html), [spotread](https://www.argyllcms.com/doc/spotread.html), [colprof](https://www.argyllcms.com/doc/colprof.html) and [xicclu](https://www.argyllcms.com/doc/xicclu.html). Apple ColorSync performs proof transforms and profile predictions in Validate.

Lightpress Printer Profiler is licensed under the [GNU Affero General Public License, version 3 only](LICENSE) (AGPL-3.0-only). You may modify and redistribute it under those terms. It comes without warranty. The app includes the full text under **About Lightpress Printer Profiler → Read the license**. ArgyllCMS and its components retain their authors’ copyrights and license notices. Graeme Gill licenses the upstream documentation separately under the GNU Free Documentation License 1.3. See the [upstream notices](https://www.argyllcms.com/doc/ArgyllDoc.html).
