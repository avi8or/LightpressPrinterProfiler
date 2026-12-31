# Lightpress Printer Profiler

I built Lightpress to use ArgyllCMS with my own printer. It’s a free Mac app for making and checking ICC profiles. Each profile describes how one combination of printer, ink, paper, and driver settings reproduces color.

[Download the Mac prerelease](https://github.com/avi8or/LightpressPrinterProfiler/releases) · [Build from source](#build-and-run) · [Read the code or contribute](CONTRIBUTING.md) · [Report a problem](https://github.com/avi8or/LightpressPrinterProfiler/issues/new)

You’ll need macOS 15 or later and a separate installation of [ArgyllCMS](#set-up-argyllcms). To measure a real print, use a supported instrument. You can [practice without one](#practice-without-an-instrument) or open existing profiles to compare proofs.

![A side-by-side proof of the same color ramps on Studio Matte and Satin. A is selected for print.](Resources/Help/proof-pair.png)

## Start here

| What do you have? | What to do next |
| --- | --- |
| A printer and paper | [Start a project](#finding-your-way-around), [lay out the chart](#profiling-a-print-condition), then [print it](#2-generate-and-print). |
| A printed target | [Match its TI2 reference and scan the sheet](#3-measure-the-sheet). |
| A TI3 measurement file | [Import the readings](#import-files), [review the patches](#comparing-chart-readings), and [build a profile](#4-build-a-profile-or-revision). |
| A profile and a second print | [Check the predictions](#check-a-profile-against-a-printed-sheet). If errors cluster in a color range, [plan a refinement](#checking-readings-and-refining-a-profile). |
| Two printer profiles | [Compare a photograph on both papers](#comparing-profiles-and-proofs). |
| One color to match | [Read a spot or measure a named color](#reading-single-colors). |
| A project from another Mac | [Copy it into your workspace](#receive-a-project-by-airdrop) or [repair a broken link](#find-repair-or-collect-files). |

For your first profile, keep one target folder together. **TI2** tells the reader where each patch is. **TI3** holds the colors you measured. The **ICC** describes how this print setup reproduces color. A second print lets you check the result.

### Illustrated guides

Choose **Help → All guides and examples** in Lightpress. The pages, pictures, practice chart, and sample image work offline. In **Help → Lightpress Printer Profiler Concepts**, press ⌘F and try “resume a scan”, “gamut cutoff”, or “mapping variant”. Expand a topic for instructions and a link to the walkthrough.

| In the Help menu | What you’ll learn |
| --- | --- |
| [Set up a project and print a target](Resources/Help/projects-and-targets.html) | Choose paper and reader settings, print at actual size, and [follow a job](#follow-a-job-in-the-task-log). |
| [Add colors to a target](Resources/Help/patch-design.html) | [Sample an image](#add-colors-to-a-target), reuse saved patches, and [review duplicates](#review-duplicates-across-sources). |
| [Measure a chart and build a profile](Resources/Help/measure-and-build.html) | Identify the physical print, recover a scan, and save a profile revision. |
| [Check a profile against a printed sheet](Resources/Help/printed-sheet.html) | Interpret a patch error, save the check, and [share a target](#use-one-target-for-two-papers). |
| [Compare profiles and soft proofs](Resources/Help/compare-profiles.html) | Interpret color bands, try a paper white, and check the selected print output. |
| [Measure a color with Spot Read](Resources/Help/spot-read.html) | Average readings, compare prints, and measure a specified Lab color. |

**Help → Detailed workflows** has eleven more guides. If you’re reading on GitHub, follow the examples in this manual or open the [Help index](Resources/Help/index.html) in a local browser. GitHub displays the HTML source.

| Try this | Detailed workflow |
| --- | --- |
| Make a chart for a photograph | [Sample the same yellow in three places](Resources/Help/image-target.html) and [choose layout and output options](Resources/Help/target-options.html). |
| Practice an interrupted scan | [Retry a row and resume a scan](Resources/Help/scan-recovery.html) with the simulated reader. |
| Plan a build | [Choose the build settings](Resources/Help/build-options.html) or [look up an advanced `colprof` option](Resources/Help/colprof-settings.html). |
| Keep a working profile while you experiment | [Compare variants and keep revisions](Resources/Help/profile-history.html). |
| Decide what to check on paper | [Filter a gamut warning by predicted shift](Resources/Help/proof-warnings.html) and [make a diagnostic strip](Resources/Help/refinement.html). |
| Set up a reader or recover a job | [Choose Spot Read options](Resources/Help/spot-options.html), [review the app settings](Resources/Help/settings.html), or [find and recover a project](Resources/Help/project-recovery.html). |

Graeme Gill’s [ArgyllCMS](https://www.argyllcms.com/) generates patch values and chart layouts, runs the instruments, and fits printer profiles. Lightpress connects the settings and images to each print record, reading, and profile revision. The [tool reference](Resources/Help/sources.html#tools) shows what runs at each step. Screenshots use example projects and readings.

### Three things to try without a printer

- **[Trade two duplicate samples for two new colors](#add-colors-to-a-target).** Start with the [Blue hour picture](Resources/Help/blue-hour.png) and a spread of 96 colors.
- **[Practice a short pass and an interruption](#practice-without-an-instrument).** Save the [eight-row TI2](Resources/Help/practice-strips.ti2) and use the simulator. See how Lightpress answers a retry prompt and remembers the remaining row.
- **[Compare warning thresholds](#read-the-color-bands).** See which parts of the sky and lake stay highlighted when you increase the cutoff. You can compare the screenshots right here.

## Set up ArgyllCMS

Graeme Gill’s **ArgyllCMS** generates charts, drives the instruments that read them, and builds profiles. You can [support his work](https://www.argyllcms.com/#contribute) to help maintain ArgyllCMS and add instrument support.

Choose **Help → Set Up ArgyllCMS…** to see which tools Lightpress found. If all ten are available, you can [start a project](#finding-your-way-around).

1. [Download ArgyllCMS for macOS](https://www.argyllcms.com/downloadmac.html). Choose ARM 64-bit for Apple silicon or AMD 64-bit for Intel.
2. Open the archive in Finder. Keep the extracted folder together so the tools can find their reference files. Move the whole folder to Applications or another permanent location. See the [macOS installation instructions](https://www.argyllcms.com/doc/Installing_OSX.html).
3. In **Help → Set Up ArgyllCMS…**, click **Check Again**. If a command is still missing, click **Choose Folder…** and select the extracted folder or its `bin` directory.

Lightpress remembers the selected folder on this Mac. **Use Automatic Search** clears it. Automatic search checks standard Homebrew locations, Argyll release folders directly inside the system and user Applications folders, and absolute directories on the app’s `PATH`. The [Homebrew formula](https://formulae.brew.sh/formula/argyll-cms) also supplies the tools.

<details>
<summary>See where Lightpress found the ten tools</summary>

![ArgyllCMS settings show ten tools found in a Homebrew installation. Installation instructions are expanded.](Resources/Help/argyll-setup.png)

</details>

If you moved the tools from another Mac, check that they support this Mac’s processor. Lightpress skips incompatible executables.

## Build and run

Install the Xcode Command Line Tools for the Swift compiler and macOS SDK. In Terminal, switch to the repository folder and run the build command.

```sh
./script/build_and_run.sh --build
```

The [build script](script/build_and_run.sh) creates `.build/Lightpress Printer Profiler.app` for Apple silicon and Intel. Open the app in Finder. To build and launch it in one step, omit `--build`.

A build replaces the app at that path. Keep any downloaded release you want to preserve elsewhere. The Help bundled with a prerelease matches that build. This README follows the source in this repository. See the [developer setup](CONTRIBUTING.md#build-locally) for a first build and a guided code tour.

## Finding your way around

On first launch, choose where Lightpress should save projects. **Use Default** selects `~/Library/Application Support/Lightpress Printer Profiler/Projects`. Use **Choose Folder…** for another writable local folder outside any project or backup. You can still export to a cloud folder. New projects and Current Work use that folder. Changing it later in **Settings → Workspace** leaves existing projects in place.

<details>
<summary>See the first-launch folder choice</summary>

![First launch shows the default project path, Choose Folder and Use Default. The examples use the sample account Alex.](Resources/Help/workspace.png)

</details>

Open **Project** in the toolbar and choose **New Project…**. Give it a name you’ll recognize on a printed sheet.

Lightpress gives each project a named folder and creates `Targets`, `Measurements`, `Profiles`, and `Validation` folders as needed. Older projects can still have a `Readings` folder. Work you start outside a project appears in **Current Work**.

Use one project for each print condition. You can reuse a saved printer or paper in **Printer setup**. Give each printer its own name, even if two units share a model. Enter the brand under **Paper manufacturer** and the product under **Paper**. **Printers** and **Papers** list the projects that use each record.

- **Projects** lists your projects. Press ⌘F to search by name, printer, paper, or setting. Double-click a row or press Return to resume the page under **Opens in**.
- **Active Project Overview** shows the next step for your goal, the print condition, revisions, and history. Open **Targets**, **Prints**, **Measurements**, **Profiles**, **Validation**, or **Spot Read** to browse this project. Follow **Related items** from a check to its inputs or from a scan to its print.
- **Library** pages keep the active project open. Click its name in the toolbar to check the print condition, switch projects, or close it. **Profiles** includes Proof.
- **View → Show Task Log** opens [live output for the current job](#follow-a-job-in-the-task-log). Answer instrument prompts in the scan or Spot Read console.
- **Go** lists keyboard shortcuts. Press ⌃⌘S for the sidebar or compact destination menu, ⌥⌘I for the inspector, and ⌥⌘L for the profile list where available. **Actions** lists commands for the page you’re on.

![Printer setup records a Canon PRO-6600, Daguerre Canvas, front side, Canvas driver setting, High quality, and color correction off.](Resources/Help/printer-setup.png)

The paper name identifies the stock. The media setting identifies the option in the driver. Record both and check the driver before each run.

### Import files

Press ⌘O or open **File → Import**. Choose **Project…** for a complete project folder. For individual inputs, check **Import into** and choose an existing project, **New Project**, or **Current Work**.

| Choose | What you’ll need |
| --- | --- |
| **Target…** | The TI2 patch reference. Keep the matching printable pages and any patch roles with it. |
| **Measurements…** | A TI3 measurement file. If several charts match it, choose the one you printed. |
| **Verification Chart and Readings…** | The TI2 followed by its TI3. Choose **Use These Readings** to select the pair in Validate. This reserves the readings for checks. **Allow These Readings in Build…** releases only eligible rows from a complete characterization set. |
| **ICC Profile…** | A printer profile to add to the project. Use **Add Profiles to Library…** to browse profiles outside a project. |
| **Files or Folder…** | A group of files to inspect. For a folder, review the charts and pages, then choose **Add Files to Library…** to select what to keep. |

Check **Copy files into project folder** to give the project its own copy. Leave the box off to link the original. Keep the file and its drive available.

#### Use an ICC in another app

Built profiles stay with the project or Current Work. A project can also link to an imported ICC. **Add Profiles to Library…** keeps standalone profiles in a separate library in Application Support, as links or copies.

To install a profile, Control-click it in **Profiles** and choose **Install for My Mac**. Lightpress puts a copy in `~/Library/ColorSync/Profiles/Lightpress Printer Profiler`. Building or importing a profile leaves ColorSync alone. **Uninstall Lightpress Copy from My Mac** moves the installed copy to the Trash. If a project links to that file, copy it into the project first.

### Use one target for two papers

Suppose **Metallic** has the chart you want to print on **Baryta**. Keep one set of printable files and record a separate print for each paper.

1. Open **Baryta**. Click **Active Project Overview** and choose **Project Actions → Add from Another Project…**. You can also choose it under **File → Import**.
2. Check that the heading reads **Add to Baryta**. Choose **Metallic** from the **From** menu. Search by name or filter by type. Command-click to select several items.
3. Select the target and check **Included files**. This example links only the patch reference, `Sheet 02.ti2`. Leave **Copy files into project folder** off and click **Add**.
4. In **Active Project Overview → Targets**, select the target. **Added from** shows Metallic. The two projects now use the same reference. Metallic keeps its own readings and profile.
5. Print the matching TIFF, PostScript, or EPS pages on Baryta. In **Record print**, enter the mark on your new sheet. Measure it in **Measure & review**.

<details>
<summary>See the shared reference before and after adding it</summary>

![Add to Baryta shows Metallic as the source. Sheet 02.ti2 is selected and the copy option is off.](Resources/Help/add-from-project.png)

![Baryta lists one target linked to Metallic. Its other tabs have no records yet.](Resources/Help/project-overview.png)

</details>

To start from an item in the source project, select it on Overview and choose **Use in Another Project…**. If the destination already has the item, choose **Show in Project**.

A target includes the printable pages saved with it. Readings include their known target and original print details. A profile keeps its revision and known build inputs. You can use an imported ICC even if its training data is unknown.

**Keep Current Selection** saves readings for later. **Use These Readings** selects them in the named tool. **Measure & review**, **Build profile**, **Validate**, and **Refine** keep their own choices. Readings from a different paper or another conflicting print condition are **Comparison only**. You can compare them in Measure & review. You’ll need matching conditions to build, refine, or verify a profile.

### Find, repair, or collect files

Open **Project Actions → Manage Files…**. Select a file to see where it lives and which projects use it. **Linked** means the project refers to an original elsewhere. **Shared** means several projects use the same file. The original can be inside one of those projects. **In Trash** means the original is in the Trash. Put it back, or copy it into the project before you empty the Trash.

![Baryta lists Sheet 02.ti2 as Linked and Shared. Used by lists Baryta and Metallic.](Resources/Help/manage-files.png)

| If you want to… | Choose |
| --- | --- |
| Find the original or inspect its checksum | **Show in Finder** or **File Actions → Get Info**. Use **Show Related Files** to select its companions. |
| Repair a missing link | Reconnect the drive first. Choose **Relink File…** and select the original. If other files moved with it, select **Find other missing files in this folder**. Review the matches and click **Relink**. The repair applies to all projects sharing that original. |
| Reconnect a target folder | Select the folder and choose **Relink Folder…**. Choose the folder that contains the TI2 and its printable pages, then click **Check Folder**. Review which projects use it before you click **Relink**. |
| Keep a changed file | Choose **Add as New Version…**. To use the earlier version, locate a matching backup. Saved results remain available, but Lightpress can’t recreate overwritten files. |
| Keep selected files locally | Select them, choose **File Actions → Copy into Project…**, and review the companions and space required. Only this project switches to the copies. |
| Bring all linked files into this project | Choose **Project Actions → Collect Files into Project…**. Resolve missing files first. Files already in the project stay in place. |
| Stop using an item | Click **Remove File…**. For several files, check the count on the review button. Review related items and saved results. **Remove from Project** keeps the files in Finder. |

To remove **unassigned imports**, open **Projects**. Command-click individual imports or Shift-click a range. Leave Current Work out of the selection. Click **Remove Import…** or press Delete. For multiple imports the button shows the count. Review the files. **Remove from Library** keeps them in Finder. **Move to Trash**, when available, also removes the listed local copies. Linked originals stay in place.

If a whole project folder moved, use **Locate project…** in **Projects** or **Locate…** in **Settings → Workspace**. Select the original project folder.

Lightpress checks saved records when it starts, even with no project open. If **Issues** appears in **Projects**, select it and click **Details…** beside a project. The sheet identifies the problem and the path to `project.json`. **Show in Finder** reveals the folder. Reconnect an intact working folder for that project with **Locate Project…**, or restore the original folder from backup and choose **Check Again**. Other projects remain available.

If **Issues** reports an unreadable project record, [inspect the reported file](Resources/Help/project-check.png) before replacing anything. **Check Again** checks the folder you restored. It can’t recreate lost measurements. If a transfer stopped halfway, [check Pending Exports](Resources/Help/pending-exports.png) for a retained local copy.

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

![The Metallic project in Alex’s Downloads folder will be copied into Print Projects. Both locations are shown before import.](Resources/Help/copy-project.png)

If **Open in Place** is available, it continues using the registered folder. Choose **Copy into Workspace** to work from the new location. If another folder with the same project ID is already registered, use **Open Existing Project** or **Locate Original…** to preserve its history.

Only import projects you trust. A project can depend on external files. If required files are unavailable, reconnect the drive or ask the sender for **Project Actions → Export Portable Project…**. The sender should review the file count and size, restore missing inputs, and send the entire exported folder. Check the pages, readings, and profiles in the working copy before putting the received folder aside.

When a referenced design file is unavailable, **Import and Relink Later** keeps the rest of the project and lists what you need to locate before generating again. Use **Locate…** in Patch Design, Target Layout or Revise Target. A missing or altered file that belongs inside the received package can still prevent import.

Lightpress checks imported ICC revisions against their saved SHA-256 checksums. For older revisions without a checksum, an export can record only the bytes available at export time.

### Working without a project

Open any tool to start **Current Work**. When you open a project, Lightpress saves that draft separately. Choose **File → Close Project and Resume Work** to return to it. If there’s no draft, the command reads **Close Project**. If you start new work while an earlier draft’s drive is disconnected, the earlier draft appears in **Projects** when the drive returns.

**File → Add Current Work to Project…** keeps targets, readings, print records, revisions, checks, and imports together. A new project takes your print settings and patch plan. An existing project keeps its own. If both have proofs, save Current Work as a new project to keep both. Review any differences before adding the files. **Undo Add to Project** is available briefly, until the work changes.

Spot Read keeps a separate session for each project and one for Current Work. Choose **Save Session…** for a separate copy or **Export…** for a spreadsheet.

## Profiling a print condition

Use the same print settings all the way through. If you change paper, ink, media setting, or driver quality, keep the new condition separate. For a first pass, follow the four numbered sections. Custom sources, duplicate review, and refinement are optional.

### 1. Plan the chart

In **Printer setup**, record the printer, ink, paper, media setting, quality, and driver settings. Open **Generate Target → Target Layout**. If a saved chart appears, click **New Target Draft**.

1. Enter the total in **Patch Design** or **Target Layout**. Both views share the draft. Type `3000` to plan 3,000 patches. A valid number updates the allocation and layout automatically. If the field is empty or the number is below the minimum, the previous valid plan stays intact. Under **Media**, you can also start with a sheet allowance or roll length. Dimensions accept inches and millimeters.
2. Under **Reader**, choose your instrument, holder, pass span, and patch size. Under **Placement**, set scan direction, spacers, order, and labels. Check the preview.
3. In **Patch Design**, choose **ArgyllCMS spread** under **Generator** for general coverage. Try **Lightpress mix** if validation shows larger errors near the surface of the RGB cube, where at least one channel is at its minimum or maximum. Moving **Boundary mix** toward **More on surface** trades interior patches for surface patches.
   To test a change to the boundary mix, select **Include faces, edges and grays** under **Allocation** or **Target Layout → Placement → Validation sampling**. Keep the same measured checks out of both fits. A face or edge describes the RGB values. It needn’t be the edge of the printed gamut.

   Under **Allocation**, reserve colors for validation and print repeats to check consistency. **Scale with total** adjusts both counts. With automatic reserves, a new 3,000-patch draft has 2,571 fitting patches, 343 checks, and 86 repeats.

   The 48-patch starter chart lets you practice. For many RGB printers using lookup-table profiles, [ArgyllCMS suggests about 500 to 3,000 patches](https://www.argyllcms.com/doc/targen.html). Check the number and range of distinct fitting colors before deciding how much paper to use.
4. In **Output**, check each sheet or roll cut. **Files** controls format, TIFF options, calibration, precision, and dithering. **Encoding** covers compatibility, channel encoding, and logging.

<details>
<summary>Read a sheet allocation and check the last cut on a roll</summary>

On this small sheet, the 145 places include 140 build patches, three validation patches, and two repeats. The coverage warning matters even when all the patches fit.

![Patch Design shows a small sheet with 145 positions. The sidebar lists three additional patch sources.](Resources/Help/roll-design.png)

For a roll, choose **Target Layout → Media → Media feed → Roll · cut sections**. Enter `36` in the inch field for **Width** and check the matching 914.4 mm. **Sheet / cut** sets the length of a full piece. **Shorten to fit** allows a shorter final cut.

![In this separate roll layout, cut 3 of 3 is 184 mm long. Shortening the last 515 mm cut saves 331 mm of paper.](Resources/Help/roll-layout.png)

</details>

#### Add colors to a target

In **Patch Design**, click **Add Source…** beside **Sources** in the right sidebar. Choose **Hide Settings** to enlarge the previews and table. **Show Settings** brings the controls back.

**Try a chart for one picture.** In [Blue hour](Resources/Help/blue-hour.png), the sun, sail, and reflection share the same yellow. A regular spread gives you broad coverage. Adding your own samples lets you include small details that a general set might miss.

1. Start a fresh draft with **ArgyllCMS spread**, **Patch count** 96, and zero gray steps. For this exercise, turn off **Scale with total**, set **Validation** and **Repeats** to zero, and use uncalibrated 16-bit TIFF output. ArgyllCMS [`targen`](https://www.argyllcms.com/doc/targen.html) supplies the base colors.
2. Choose **Add Source… → Image Samples… → Choose Image…**. Open the PNG. Turn **Auto** off and select **Original RGB**. Select **Point**. Use **Add drawing by coordinates…** for [eight points](Resources/Help/lake-samples.png). Start with the sun (829, 158), sail (642, 549), and reflection (829, 558). Then enter (203, 88), (530, 273), (455, 416), (999, 361), and (232, 492).
3. Choose **Review samples…**. Check that the first three all read 255, 223, 147. Click **Use 8 samples…**. Choose **Add 8 patches** and click **Add Source**. You now have 104 patches.
4. Open **Review Duplicates…**. [The three yellows form one group](Resources/Help/lake-duplicates.png). Mark the two extras. Choose **Reduce total to 102** to free two spaces or **Keep 104 with 2 new colors** to spend them on additional coverage. Check the layout before applying.

![Lightpress shows the revised chart after replacing two duplicate yellow samples.](Resources/Help/lake-result.png)

With the second choice, Lightpress checks candidates from `targen` against the values that will actually print. This example ends with 98 generated colors and six image samples. If you want to test repeatability, you can keep all three yellows. Restore any validation and repeat patches you need before planning a production chart.

**More ways to add colors**

![The chart combines 1,300 generated patches and 100 from Sample ramps.tif. Show patches highlights the samples on the sheet, in the cube and in the table.](Resources/Help/patch-design.png)

- **Image Samples…** opens a file or copies the image, crop and marks from Proof. Mark details with **Point**, **Line** or **Area**. With **Auto** on, enter the total under **Requested**. Auto keeps your marks and fills the remaining places from the crop. Use **Printer RGB** with the profile for your printer and paper, or **Original RGB** to test the file’s channel values.
- **Saved Patch Set…** lets you choose build patches from an earlier target in this project or another one. Click the first row to replace the initial selection, then Command-click each additional row. Check the selected count before clicking **Review Paper Use…**.
- **Custom RGB…** lets you enter several sets of device values.

To add one color, type its values at the top of the **Patch RGB table** or choose **Sliders…**. Use **RGB** for device values, **HSB** to adjust hue, saturation, and brightness, or **Lab (D50)** to convert a color to sRGB. Click **Add Patch…** to review the result.

<details>
<summary>See image samples, saved patches and the color sliders</summary>

**Image Samples** keeps the 18 marked pixels in this crop and adds 14 automatic samples. Change **Requested** or edit the marks before reviewing.

![A point, line and area marked on a color ramp. Auto brings the count to 32 usable samples.](Resources/Help/image-samples.png)

Click **Review samples…** and select a swatch to inspect its values. **Exclude pixel** leaves it out. Here **Use 32 samples…** takes the current set to the paper estimate.

![The teal sample at X 251, Y 151 has source and Original RGB values of 0, 125, 125.](Resources/Help/review-samples.png)

**Saved Patch Set** separates build rows from checks and controls when the earlier chart records their roles.

![IDs 1 and 6 are selected from the 98 build patches in Canvas-full.ti2. Review Paper Use is available.](Resources/Help/saved-patch-set.png)

**Sliders…** shows the numbers the chart will use. A Lab-to-sRGB conversion alone can’t predict a print.

![The Lab sliders show 45.16, 57.34, 46.53 and the resulting device RGB values are 196, 50, 32.](Resources/Help/patch-sliders.png)

</details>

Compare the sheet counts or roll lengths. Adding patches keeps all generated colors. Replacing patches keeps the total and recalculates the remaining generated colors. Here, replacing 100 changes 101 generated colors. To find the new patches, expand **Sources**, select a row, and click **Show patches**.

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
<summary>See the two outcomes for ten extra patches</summary>

The first screenshot uses sheets and the second uses a roll. Compare the distinct color counts. To compare paper use, check both choices on the same media.

![Reduce total to 2,990 removes ten occurrences and keeps 2,561 distinct build colors.](Resources/Help/review-duplicates.png)

![Keep 3,000 with 10 new colors fills the freed places with ten unique output codes.](Resources/Help/keep-total.png)

</details>

Check the estimate before clicking **Apply**. Both views update together. Lightpress turns off **Scale with total** to preserve the validation and repeat assignments. Use **Edit → Undo** to restore the earlier draft.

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

In **Output**, check the format and choose **Generate Targets…**. ArgyllCMS [`printtarg`](https://www.argyllcms.com/doc/printtarg.html) lays out the patches and writes the TI2 reference. **Generate in Project** writes to the project’s Targets folder. **Choose Another Folder…** lets you pick another location. Keep the printable pages, TI2, `patch-roles.csv`, and `SHA256SUMS` together. For an interrupted cloud export, use **Settings → Workspace → Pending Exports…** to retry or reveal the local files.

<details>
<summary>Why does a 99-patch chart have a reference for 98 patches?</summary>

In this [output example](Resources/Help/target-output.png), two full cuts hold 49 patches each. The shortened last cut has its own reference for the remaining patch. The [generation dialog](Resources/Help/generate-target.png) counts all three cuts.

![Saved Targets lists the two TIFFs that share Canvas-full.ti2. The reference covers 98 patches.](Resources/Help/saved-targets.png)

Check **Measurement reference** and **Print files** under **Saved Targets**. Record and measure each set. Use **Build from All Cuts…** to include both readings.

</details>

**Print at actual size with color correction off in both the printing app and the driver.** The printer must receive the device values on the chart. Mark the sheet so you can recognize it later.

In **Record print**, check the files you printed and enter the sheet mark. Choose **Other Files…** for substitutes or **Not recorded** if the files are unknown. Click **Record printed job**. For another copy, choose **New printed job**. Use **Save changes** to correct the mark or supply missing details.

![Record print links the mark Canvas 01 to two TIFFs. The settings include Canvas media, High quality, and color correction off.](Resources/Help/record-print.png)

**Does a 36-inch project show A3?** Check which export is selected in **Saved Targets**. The draft and an earlier target can use different paper.

- **New Layout from This Target** reuses the printed patches and calibration. If there’s no saved draft, Lightpress can recover paper, reader, and placement from the selected target’s verified settings.
- If a loose TI2 lacks paper information, choose the actual **Media feed** and dimensions before making a new layout.

**Revise Target…** starts from an earlier chart. When generating, choose **Revision** to keep it with the original or **New target** for a separate history. **Change Grouping…** reorganizes that history without moving files or changing earlier prints.

#### Follow a job in the Task Log

The status bar shows the current stage, elapsed time and progress when available. Click **Task Log…** or choose **View → Show Task Log** to see live output for target generation, profile builds and other jobs. Some stages only report their name.

<details>
<summary>See a finished target job</summary>

![Task Log shows two printtarg steps and the confirmation Saved Canvas.](Resources/Help/task-log.png)

Wait for the saved location before printing. A tool finishing one step still leaves Lightpress to save the files and register the target.

</details>

- Select a recent job to inspect it. Click **Follow Current** to return to live output. **Cancel Task** appears while it’s safe to stop.
- If Lightpress skips an import, choose the import task to see which files it couldn’t read and why. For a failed automatic save, keep the project open, check the reported folder, then choose **Retry Save** from the project menu.
- If generation fails, choose **Show Task Log** in the alert. If the files were saved but registration failed, check the reported location before generating again.
- **Save Full Log…** includes earlier lines that may have scrolled out of view. Check personal paths and filenames before sharing the transcript.
- The Task Log is read-only. Answer instrument prompts in the scan or **Spot Read** console.

### 3. Measure the sheet

In **Measure & review**, choose the TI2 under **Patch reference** and click **Read Chart**. Match **Physical print** to the mark on the paper. If no record exists, choose **Measure Without a Print Record**. Check the reading name and condition, click **Start**, and follow the calibration prompt. **Console** keeps the instrument messages.

![Read Chart matches the mark Canvas 01 to a named reading under M1.](Resources/Help/read-chart.png)

To measure the whole chart again, choose **New Chart Reading** beside the reference. Lightpress keeps the previous reading. To correct individual rows, select the reading under **Readings** and choose **Reread Rows**. The row label sits next to patch 1, just as it does on the printed chart.

For comparisons, match the reference condition. For a new profile, let the print dry and consider the viewing light.

| Condition | When to use it | i1Pro 3 Plus adapter |
| --- | --- | --- |
| M1 · D50 | D50 viewing, especially on paper with optical brighteners | Standard |
| M0 · Legacy | Match earlier M0 readings. UV output varies by instrument. | Standard |
| M2 · UV cut | Low-UV viewing or an M2 reference | Standard |
| M3 · UV cut and polarization | Match M3 readings or suppress surface reflections | Polarizer |

[ArgyllCMS](https://www.argyllcms.com/doc/instruments.html#i1p3) lists both i1Pro 3 models under the same name before connecting. Only the Plus supports M3. Fit the polarizer before calibration and leave it fitted for the entire M3 scan. A glossy print alone doesn’t require M3.

For the Plus, the first dimension runs along the scan and the second across it. [X-Rite’s M3 minimums](https://www.xrite.com/-/media/xrite/files/literature/l7/l7-700_l7-799/l7-701-i1pro3-plus-spec-sheet/l7-701-i1pro-3-plus-spec-sheet_en.pdf#page=1) are 20 × 16 mm with the sensor ruler and 22 × 16 mm freehand. Lightpress scales both dimensions together, so its smallest freehand M3 layout uses 22 × 17.6 mm patches.

If the patches are too small, choose **M3 polarized** in **Target Layout**, generate the target again and reprint. Choose **M3** in **Measure & review** to set the actual scan condition. See the [X-Rite i1Pro 3 Plus manual](https://www.xrite.com/-/media/xrite/files/manuals_and_userguides/i/1/i1pro-3/i1pro3plus_la_manual_qsg.pdf#page=20) and [ICC measurement guidance](https://color.org/whitepapers/ICC_White_Paper3_Measurement_v2.pdf#page=3).

**Keep both hands on the ruler and reader.** When ArgyllCMS [`chartread`](https://www.argyllcms.com/doc/chartread.html) reports an unreadable strip, it normally waits for a key to retry. Lightpress answers that prompt up to three times by default. Wait for the same letter and scan the strip again. Answering the retry prompt leaves the patch count unchanged.

![The first pass on row C was short. Lightpress has answered the retry prompt and the count remains at 20 of 80.](Resources/Help/scan-automatic.png)

- A wrong row or unexpected patch color pauses the scan by default. Check the print, then choose **Retry** or press Space. **Keep as Row A** assigns the reading to A. Verify the letter before accepting. Adjust the three cases separately in **Settings → Measuring**.
- ArgyllCMS supports resuming a partial chart with `chartread -r`. Lightpress matches the partial file to the reference, shows which rows remain, and keeps each attempt in **Session history**.
- If a row printed badly, choose **Skip Row** before accepting it. Read the good rows. When the skipped row comes back, choose **Save Partial… → Save Partial Reading**. Skipping keeps any readings you already accepted for that row.
- To pause, use **Save Partial…** or **Actions → Save Partial…**. **Stop Scan** discards new readings. **Calibrate…** saves progress before recalibration.
- To resume, open **Measure & review**, select the matching **Patch reference** and saved **Readings**, then choose **Continue Reading**. Use the same sheet, instrument, measurement condition and calibration standard. If any changed, choose **New Chart Reading**.
- For a different print, choose **New Chart Reading**. **Session history** keeps earlier attempts. To recheck one patch, Control-click it and choose the Spot Read action.

<details>
<summary>See how to save 70 patches and finish the last row later</summary>

In this test scan, G is the only unread row. Click **Save Partial…**, then **Save Partial Reading**. Choose **Continue Reading** on the same print. If the reader reports an uneven patch, check for a crease and scan G again. Click **Finish** when all 80 patches have readings.

![G is marked unread with 70 of 80 patches measured.](Resources/Help/scan-unread.png)

[Wrong row warning](Resources/Help/scan-wrong-row.png) · [Save confirmation](Resources/Help/scan-partial.png) · [Continue with the same settings](Resources/Help/continue-reading.png) · [All rows scanned](Resources/Help/scan-finished.png)

</details>

In **Active Project Overview → Measurements**, check **Origin**. **Recorded** means the reading identifies a print. **Confirmed** means someone identified it later. **Suggested** means the layout matches a possible print. **Unknown** means the print hasn’t been identified. Use **Identify Print…** to confirm a match or **Print unknown** to clear a mistake. **Record print → Print Actions** lists the readings acquired or confirmed for that print.

### 4. Build a profile or revision

In **Build profile**, match **Patch reference** and **Readings** to your print. Check how many patches from the original target will go into the profile. The build controls are right below that count.

- **A row is unread.** Choose **Continue Reading** to scan it. To skip it, click **Finish Measuring** and then **Build Profile…**. You can also click **Build Profile…** directly and confirm **Use Measured Patches**. The project can stay in progress.
- **A reading looks suspicious.** In **Rows**, sort by **Max ΔE00** to find a single outlier or **Mean ΔE00** to check a whole strip. Click the blue patch label to compare the measured color with the ArgyllCMS chart estimate in **Patches**. Check the print or reread the row. A large difference can be genuine.
- **The print is damaged.** Uncheck a row or click a color to omit or restore it. In **Patches**, select several with Command or Shift and click **Omit Selected**. Filter by **Omitted** to check the result. [See a worked example](Resources/Help/build-options.html#omit).
- **The print spans several cuts.** Review the patches for each reading, then choose **Build from All Cuts…** and match each cut to its reading.

Lightpress checks the measurements against the chart and prepares the fitting rows. ArgyllCMS [`colprof`](https://www.argyllcms.com/doc/colprof.html) fits the model and writes the ICC file. The fit needs a measured paper-white patch. Unread colors are left out, which can reduce accuracy. You can [continue a partial scan](#3-measure-the-sheet) in **Measure & review**.

In **Save as**, choose **New Profile** to keep an alternative in the same project. To continue a profile’s history, pick its name under **Revise Existing Profile**. The menu shows the next revision number. The same choice applies when you reuse saved settings, build a mapping variant or refine a profile.

After building, find the revision under **Build profile → Profiles and revisions**. Click **Show Profile in Finder** to select its ICC file. Copy it to share it and leave the project’s copy in place.

To reproduce a revision after changing your patch selection, Control-click it in **Profiles** and choose **Rebuild with Saved Settings…**. Check the restored count before building.

![Build profile shows Matte 01.ti3, 3,440 measured patches, New Profile with revision 1, and the quality and mapping options.](Resources/Help/build-profile.png)

To choose the revision tracked in **Active Project Overview**, Control-click it in **Profiles** and choose **Make Current**. A new project starts without a current revision. Building another profile or revision leaves your choice in place. Each revision keeps its own checks.

Choose quality and the Lab or XYZ profile connection space. Device channels come from the readings. Under **Settings → Profiles**, enter your default copyright notice and choose whether to use the project’s printer manufacturer and model. New builds start with these values. You can edit or clear them in **All Argyll options**. Reopening a saved recipe restores its values.

Search **All Argyll options** by name or command flag. Flags are case-sensitive. For example, `-nP` and `-np` control different settings. Click the info button beside a setting to see when to use it. **Command preview** shows what will run. **Show field** takes you to a setting that needs attention.

Under **Fit inputs**, decide what each reading contributes.

| Choice | Effect on the fit |
| --- | --- |
| **Keep each fitting observation, including repeats** | Measuring a color more often gives it more weight. |
| **Average repeats** | For eligible RGB charts, ArgyllCMS [`average`](https://www.argyllcms.com/doc/average.html) combines the repeats into one observation per distinct fitting value. |
| **Include held-out patches and controls** | Uses reserved measurements. Unread and deliberately omitted patches stay out. Test this revision with fresh readings. |

For spectral readings, check the illuminant and observer. Recalculating the colors from spectra can give different values from the Lab or XYZ columns recorded by the instrument.

The Adobe RGB (1998) baseline supports perceptual and relative colorimetric rendering in one ICC. Depending on your inputs, you can also adjust viewing conditions, black generation, and gamut mapping. With a source ICC and perceptual and saturation mapping, leave **ICC compression (%)** blank for the full source gamut. A percentage alone doesn’t guarantee that ArgyllCMS will change a table.

Click **Build profile**. When the build finishes, **Profiles** selects the revision. **Install for My Mac** makes a user ColorSync copy.

## Check a profile against a printed sheet

A fit shows how closely the profile reproduces the readings used to build it. To test another run, print and measure a separate chart under the same conditions. Use **Validate → New Verification Chart…** to make one. Test patches check predictions. Repeated values help compare print runs.

For a saved check, Lightpress uses Apple ColorSync to predict the print in absolute colorimetric intent. When it needs to convert spectral readings for the revision’s viewing light and observer, it uses ArgyllCMS [`spec2cie`](https://www.argyllcms.com/doc/spec2cie.html). Lightpress records which patches and physical print you used for the check.

The six readings below are calculated examples. For a production check, measure the print with an instrument. See **Help → Check a profile against a printed sheet** for the full walkthrough.

1. In **Validate**, choose the chart, readings, and profile revision. Click **Validate Profile**.

   ![Validate pairs Sheet 02.ti2 with six readings in Sheet 02.ti3 and revision 1 of the printer profile.](Resources/Help/select-sheet.png)

2. In **Profiles → Readings**, check the profile revision and the readings filename. Choose **Record Source for A…** and identify how this sheet relates to the build sheet. Choose a separate print run only if the print and measurement conditions match. Enter the job reference. If you can’t identify the sheet, leave the source unrecorded.

   ![The operator reports a separate run under the same condition and enters Metallic · sheet 02 as the job reference.](Resources/Help/record-source.png)

3. Sort the ΔE00 column with the largest errors first. Select a patch, find its position on the sheet, and compare measured and predicted Lab. A smaller ΔE00 means a closer match. Read the group label before comparing medians. Fitting patches, holdouts from the same sheet, and independent checks answer different questions.

   ![Patch A3 has the largest error at 3.958 ΔE00. Its measured lightness is 53.9 and predicted lightness is 49.9.](Resources/Help/inspect-patch.png)

   The median is 0.432 ΔE00. A3 stands out because it printed four L\* units lighter than predicted. On a real print, inspect the patch for damage or a misread. The operator reported a separate run. The files leave the measurement conditions unknown, so check the records before comparing results.

   For two RGB profiles, sort **Outside both fits** to find measurements at printer values unseen by either fit. Zero checks in a region leave its accuracy unknown. Equal RGB values can print with a tint. **Predicted C*ab < 5** counts predictions near the neutral axis for each profile, regardless of the RGB values.

4. Click **Save Check to Project History**, wait for the saved date, then choose **Show in History**. **Save New Check to Project History…** keeps another dated result. If Lightpress can’t verify an older check’s inputs, the original stays in History. If the button names **Library**, the result stays outside the project.

   ![Metallic shows one saved entry in Validation and all three required steps completed for Keep a profile in check.](Resources/Help/saved-check.png)

## Comparing chart readings

In **Measure & review**, read **Compare with** before interpreting ΔE00. Lightpress first looks for a matching earlier scan, then a verified chart estimate. Without either, it shows the measurements alone. **sRGB swatch** displays device values as sRGB for orientation. To compare measurements with a profile’s predictions, use **Validate**.

![Measure and review shows 3,440 measured patches with Chart estimate selected. The print run is unknown.](Resources/Help/review-readings.png)

Full coverage tells you that each patch has a reading. It can’t identify the sheet. Confirm the print separately.

Color swatches appear beside the readings by default. Uncheck **Color patches** to hide them. This leaves the readings and the patches you’ve chosen for the profile unchanged.

**Show repeat pairs** lists the largest spread for each repeated device value. **Show all readings** returns to the selected patch. **Copy values** copies the source precision and headings.

Choose a baseline under **Compare with**. To compare several readings, open the **…** menu beside **Readings** and choose **Compare Readings…**. Match the print and measurement conditions before drawing conclusions. A comparison can include readings from another project without changing your build inputs.

<details>
<summary>File formats and matching rules</summary>

**Other Readings…** accepts printer TI3 files, single-condition CGATS text, CSV, and TSV. For a profile build, use a measured printer TI3.

- Include a patch ID, device R, G, B, and measured Lab or XYZ. Confirm the RGB scale if units are missing. For relative XYZ, use white Y = 100.
- Lightpress uses D50 and 2° when the file omits the illuminant and observer. For Lab data, confirm the reference white used in the calculation. It can differ from the illuminant. Supply original XYZ values if you’re unsure.
- Lightpress compares D65-relative Lab through XYZ and keeps the original columns.

For two readings of the **same chart**, Lightpress matches patch IDs and device values. **Across charts**, it matches delivered device codes when both precisions are known. Otherwise it groups values to 0.1% per channel and leaves out ambiguous matches. Repeated recipes contribute mean Lab.

Check the matched count beside the median and maximum ΔE00. The 95th percentile appears for 20 or more matches.

</details>

## Checking readings and refining a profile

In **Refine**, choose the revision and its original measurements. Check shadows, highlights, neutrals, near-neutrals, and the six hue groups. If there are no held-out or independent readings, the errors tell you how closely the profile fits its own readings.

For an imported RGB profile, use embedded measurements when available or choose the original TI3. Confirm which file supplied the fit. Review any conflicting check history. Keep the file available if you use it for this session. A project copy stays with the profile.

### Investigate a color in a photograph

1. Choose **Refine → Patches from an Image…**. In Proof, mark at least two points and select A or B.
2. Choose **Inspect Sample Predictions…**. Check the profile and click **Design diagnostic strip for A…** or **Design diagnostic strip for B…**.
3. Choose **Diagnostic strip** to check predictions. To add colors to the fit, choose **Local characterization**. It includes repeats from the original chart.
4. Click **Make Chart…**. Print with color correction off and measure the strip. For local characterization, compare the repeats before combining the new readings with the originals in Refine.

[See the four points](Resources/Help/strip-points.png) and compare the [32-patch diagnostic strip](Resources/Help/strip-layout.png) with the [35-patch local characterization chart](Resources/Help/strip-local.png). The diagnostic readings stay separate from the fit. The local chart adds measurements and repeats that can help you decide whether the two print runs agree.

### Refine a range of colors

For a problem across many images, such as a cast in the shadows, try a refinement chart.

<details>
<summary>See errors by color range and the patch budget for a new chart</summary>

![Refine shows the baseline profile and readings beside error groups, added patches, repeat patches, and fresh check patches.](Resources/Help/refine.png)

</details>

1. Add patches where the errors matter to your prints. Reserve **Repeat patches** to compare runs and **Fresh check patches** to test the revision.
2. Choose **New Refinement Chart…**. Record and measure the new print.
3. Return to **Refine**. Check the measurement conditions and the repeat patches. Compare the current profile’s median error on new patches with the error on its fitting patches.
4. Choose **Build Refined Profile…** to combine the two rounds in another revision. Test it with colors left out of both fits.

### Try a different mapping with the same readings

Choose **Build profile → Mapping Variant…** to keep the fitted measurements, paper surface, and colorimetric settings. Changing the source can affect both perceptual and saturation mapping.

- Start with a saved build, its fitted readings, and its Adobe RGB, sRGB, or custom ICC mapping reference. The original build must have no image gamut.
- Select another source ICC. For a tagged TIFF or JPEG, leave ICC compression blank and use compatible viewing conditions and lookups. Lightpress asks ArgyllCMS [`extracticc`](https://www.argyllcms.com/doc/extracticc.html) for the embedded profile, [`xicclu`](https://www.argyllcms.com/doc/xicclu.html) to check the transform, and [`tiffgamut`](https://www.argyllcms.com/doc/tiffgamut.html) for the artwork gamut. `colprof` uses that gamut for the new mapping.

**Example from one sheet.** Start with an Adobe RGB baseline and choose **Make Current**. Save [an sRGB mapping variant](Resources/Help/mapping-variant.png) as a new profile. Then [revise the original](Resources/Help/revision-build.png) with just the dark-region emphasis changed. You can now compare sRGB r1 with Adobe RGB r1 and r2. [Active Project Overview](Resources/Help/chosen-overview.png) still tracks the revision you picked.

![Three ICC builds grouped under two names, with the first Adobe RGB revision still current.](Resources/Help/profile-history.png)

We built these examples with ArgyllCMS 3.5.0 from the same 125 calculated readings. Switching the source changed the perceptual and saturation output tables, while the colorimetric table stayed the same. Setting dark-region emphasis to 2 in Adobe RGB r2 left all six color tables unchanged in this example. A new recipe can produce the same tables. Check the proof with the intent you’ll print and use a separate print to test accuracy.

## Comparing profiles and proofs

Open **Profiles** to inspect one profile or **Compare profiles** to choose A and B. For a project with several revisions, choose **Project Actions → Compare Profiles**. Opening two ICC files together takes you to Proof.

| View | What to look for |
| --- | --- |
| **Gamut** | Move **Lightness slice** to compare the a\* and b\* outline. Use **Choose second profile…** to add another. |
| **3D** | Drag to orbit. Adjust visibility, solid or wireframe style, color, and opacity for each profile. **Difference** shows where one gamut falls short of or extends beyond the reference. The volume estimate uses convex outlines, which fill in dents. |
| **Analysis** in the inspector | Check paper white, measurement mode, black point, and embedded measurements. **Paper white difference** compares the papers in ΔE00. Turn on **Estimate gamut volume** for a sampled estimate. Use independent measurements to check accuracy. **Neutral axis → Gray ramp values** lists the 33 steps. |
| **Proof** | Preview artwork through a printer profile on your display. Compare papers or compare intents on the same paper. |
| **Readings** | Compare the predictions of one or two profiles with measured patches. Check the print source and save the result. |

![In 3D, a solid matte gamut and satin wireframe reveal regions where one profile extends beyond the other.](Resources/Help/gamut-3d.png)

### Set up the comparison

Open **Compare profiles → Proof** and click **Choose Image…**. Check the source profile in the header. Use the filename menu for reference ramps or **Proof → Crop Image…** to set the crop.

Choose a printer profile, rendering intent, black point compensation, and **Simulate Paper** for each side. **Simulate Paper** previews paper white and black on screen. The swatch beside it shows the paper’s L\*, a\* and b\* and its measurement mode, even with the setting off. Click **A** or **B** to choose the print output. Verify the letter and profile beside Print.

If a preview is unavailable, open **Choose Profile…** in that pane. Under **Printer profiles**, choose the profile for your printer and paper. If yours is missing, open **Profiles** and choose **Add Profiles to Library…**. If only paper simulation fails, you can choose **Show without paper simulation**. The other pane keeps its settings.

**Side by side** can lock zoom and pan. Drag the divider in **Split** or adjust opacity in **Overlay**. **Single** follows the selected output. **Swap positions** moves the proofs while keeping their letters. **Swap A and B** exchanges their settings.

In **Settings → Proof → Profile controls**, choose **Above artwork** or **In inspector**. Hiding the inspector returns the controls above the image. Choose **Save Comparison…** to keep the pair, framing, drawings, output, and analysis settings. For a single proof, choose **Save Proof…**. **View → Proof layout → Review Proof Storage…** lists the stored project proof assets. Save the pair when prompted to preserve the print IDs, preset, and observations.

### Add or change paper white

In **Profiles**, Control-click a printer profile and choose **Edit Paper White…**. You can use a compatible manufacturer ICC without its original measurements. To preview the change on artwork, open **Proof** and use the edit button beside the A or B paper swatch.

- Choose **Measure** to read blank areas of the sheet with ArgyllCMS `spotread`. Take several readings to average them and exclude any bad readings.
- **Spot Read** lets you pick a sample from **Current Session** or **Open Session…**. Use real, reflective paper measurements.
- **Enter Lab** accepts D50 values for the 2° observer. Choose the measurement condition only if known.

**Use in Proof** turns on paper simulation for that side. Save the comparison to keep the adjustment. Swapping A and B moves the white point with its profile. Choosing another profile or using **Reset to Profile** clears it. Preview changes leave print conversion and device TIFFs unchanged.

<details>
<summary>See how excluding a reading changes the paper white</summary>

![Edit Paper White shows two M2 readings. The second is excluded, leaving only the first in the average.](Resources/Help/paper-white.png)

</details>

**Save Profile…** writes a separate ICC with a new name. Choose **New Profile** to keep it beside the original in the same project. For a standalone profile, choose a project, the **Profiles library** or **Save As…**. Lightpress keeps known calibration settings with library and project copies. When using an exported ICC elsewhere, check whether the print setup requires a separate calibration curve. Install the copy separately with **Install for My Mac**.

The correction changes the media white point and preserves color tables and embedded readings. Lightpress checks the resulting white in ColorSync. If the profile uses a separate absolute transform or fails verification, the original stays intact. When ink or paper behavior changes, measure a fresh chart to characterize the new combination.

### Inspect details and sample colors

Use **Inspect** to select a detail and **Pin Detail** to keep it. With the canvas focused, hold H to hide analysis or Space to see the original. Pins stay separate from target samples.

- **Auto** adds up to 24 sample points from the image or crop. Control-click to choose 12, 24, 48, or 96. Undo removes the batch.
- Use **Point** for a small detail. Hold to preview the pixel values, then release to place it. **Line** includes both ends. **Area** samples the center of each grid cell. Overlapping samples of the same pixel count once.
- Use **Pan** to move drawings, drag handles to resize, or choose **Selection → Edit coordinates…**. Arrow keys nudge the selection. Escape deselects it.
- **Review samples and target…** shows the source channels and patch order. Choose **Create Target from Samples** for a separate diagnostic chart. It keeps repeated pixels and excludes those readings from the fit.
- To include these colors in your current draft, choose **Patch Design → Add Source… → Image Samples… → Use Proof Image**. Lightpress skips fully transparent pixels and asks before converting grayscale or CMYK artwork to sRGB.

### Read the color bands

In **Color Analysis → Predicted color shift**, the preview is compared with the source relative to paper white. The initial cutoff is 5 ΔE00. Drag a divider to move it. Click it to set the cutoff. Click a band to isolate it, then click outside to clear it. **Shown on A** and **Shown on B** reflect the visible filters. The **Image** inspector reports the full crop.

![The same cutoff highlights 82.7% of the reference ramps on Studio Matte and 55.4% on Satin.](Resources/Help/proof-bands.png)

In this crop, more of the ramps shift by at least 5 ΔE00 on matte paper. Try a photograph with colors you care about before choosing a paper.

**Which warnings matter for this print?** A profile can flag a pixel outside its gamut even when the predicted change is small. Lightpress uses Apple ColorSync for the proof and available gamut check. You choose which pixels to highlight. Try **Band display → Outside profile gamut**, **Each proof**, and **Magnitude**. Leave **Include upper band** on, link the dividers, then click 5 or 10.

| What the overlay includes | Studio Matte (A) | Satin (B) |
| --- | ---: | ---: |
| [Every gamut flag](Resources/Help/proof-flags.png) | 94.1% | 89.3% |
| [Flagged pixels that shift by at least 5 ΔE00](Resources/Help/proof-outside-5.png) | 78.3% | 49.1% |
| [Flagged pixels that shift by at least 10 ΔE00](Resources/Help/proof-outside-10.png) | 52.5% | 2.1% |
| [Every shift of at least 5 ΔE00, including in-gamut colors](Resources/Help/proof-bands.png) | 82.7% | 55.4% |

All four percentages for each paper use the entire Reference ramps crop. The cutoff changes the overlay. The profile and predicted print stay the same.

Try it with the lake picture. On B, [all flags](Resources/Help/lake-flags.png) cover 69.3% of the crop. [Outlining shifts from 5 ΔE00](Resources/Help/lake-five.png) narrows that to 23.6%. [At 10](Resources/Help/lake-ten.png), less than 0.1% remains. Hold **H** to hide the warning and inspect the ridgelines and reflection. If adjacent blues merge in the proof, lower the cutoff and check that area on paper. The right cutoff depends on your image and how the print will be viewed.

**Why does A say both 13.1% and less than 0.1%?** Look at the [10 ΔE00 example](Resources/Help/lake-ten.png). **Qualifying** in the Image inspector counts every pixel that reaches the cutoff. **Shown on A** includes only the pixels that also pass your display filters. Here, most of the large shifts occur inside the gamut. Choose [**All predicted shifts** at 10](Resources/Help/lake-ten-any.png) to find them. If the outline is faint, [switch to **Magnitude**](Resources/Help/lake-ten-tint.png) and check the trees in the lower left.

Control-click a band to edit its start, end, color, and opacity. The last band has no upper limit. If neither preview is available, choose **Show Band Settings**. Use **Colors…** beside a scale or **Color Schemes…** in the editor to save a palette.

<details>
<summary>Edit all the bands together</summary>

![Edit A bands shows the cutoff at Large, a boundary of 5 ΔE00, sRGB hex colors, and an opacity of 75%.](Resources/Help/band-editor.png)

With the dividers linked, boundary changes affect both proofs. Swatch changes affect only the side you’re editing. Click **Apply** to keep the changes.

</details>

Unlink the dividers to set different cutoffs. **Use A dividers for both** copies A’s boundaries and cutoff to B while preserving B’s colors. With the bar focused, use ↑ or ↓ to select a divider, ← or → to move it, Space to set the cutoff, Return to isolate a band, E to edit, and Escape to clear.

**Difference between A and B** compares matching pixels (> 2 ΔE\*ab by default). **Transform round-trip error** uses the selected profile (> 3 ΔE\*ab by default). **Gamut Analysis** shows profile flags. A larger flagged area alone can’t tell you which print you’ll prefer.

### Check predictions and print

1. Choose **Inspect Sample Predictions…** to check the selected points. Select a line to compare neighboring points and crops. Predictions and independent readings use absolute D50.
2. Confirm the output letter, profile, and intent. Choose **Print A…**, **Print B…**, or **File → Print…**. On a supported device-RGB queue, Lightpress converts the full-resolution crop using the selected ICC, intent, and compensation. Drawings, pins, and overlays stay off the print.
3. Inspect the physical prints. The queue can confirm submission only. Choose **Record Printed Results…** and match each side to its Lightpress submission or converted TIFF export.
4. For an external conversion, record the app’s color management module, rendering intent, and black point compensation. If two methods differ, you can’t attribute the result to intent alone.

To print elsewhere, **Export Print Package…** includes the artwork, destination profile, crop, and instructions. **Export Selected Proof Package…** keeps one side of a comparison.

<details>
<summary>Make and review an experimental test sheet</summary>

1. For tagged artwork and compatible RGB printer profiles, choose **Preview Test Sheets…**. Lightpress arranges pinned details at final print scale. Export one draft per condition. Check dimensions and color on the intended printer.
2. Enter independent absolute D50 Lab measurements in a copy of `Readings.tsv`. Enter `yes` under **Independent** for the measured rows.
3. Choose **Review Test Sheet…**. Match **Mode** (M0–M3), **Observer** (for example, `1931_2`), and **Backing** (white, black, or self).
4. Use **Merge TSV…** for more readings of this print or **New Print…** for a reprint. Judge prediction errors, repeat variation, and visual approval separately.

Keep the `Review-*.json` files with the sheet. If two people review copies separately, preserve both folders. Lightpress checks the saved sequence and warns when two edits compete for the same place.

</details>

## Reading single colors

In **Spot Read**, choose **Compare with** before measuring. ArgyllCMS [`spotread`](https://www.argyllcms.com/doc/spotread.html) runs the instrument. Lightpress lets you compare groups, exclude a bad observation, and keep the results with the project. Check the [capture options](Resources/Help/spot-capture.png) and [light and observer](Resources/Help/spot-color.png) before connecting.

| What do you want to check? | What to choose |
| --- | --- |
| How close is the print to the chart estimate? | Choose **Chart estimate** for the chart you printed, or **Open Chart Estimates…** for a TI2 file. Select the patch by its printed position. |
| Has the print changed since the last run? | Choose **Readings** for the project or **Other Readings…** for an earlier TI3. Match the patch and measurement condition. |
| Does the print match a specified Lab color? | Choose **Wanted Colors** and select the color. |
| How do two samples differ? | Choose **Nothing**, measure each sample, then click **Compare Samples…**. To use one reading as the reference, Control-click its row and choose **Use as Baseline**. |

For example, select B4 on the chart and measure B4 on the print. Lightpress shows the estimate and the measured color side by side with their difference in ΔE00. If you’ve already measured B4, select B4, click **Compare to Patch…**, and choose the sample. This leaves its original reference intact. Chart estimates guide scanning. Use **Validate** to test a profile’s predictions.

1. Under **Surface**, set optical brighteners and texture. Check the suggested condition and reading count. For prints, start with **Reflection**, D50, and the 1931 2° observer. Click the info buttons in **Session Options…** or **Build profile** for help choosing the light, observer, and brightener compensation. Reconnect after changing session options.
2. Click **Connect** and follow the calibration prompts. Click **Read**, press Space, or use the instrument button. **Console** shows the instrument’s messages and accepts answers.
3. With no patch selected, **Readings per sample** controls when averaging starts a new sample. Click **New Sample** to start one early. For a selected patch or wanted color, repeated readings under the same conditions share an average. Clear **Use** to exclude a reading without deleting it.

With no reference selected, **Save to Project** stores readings in the open project. With a linked reference, **Save Check to…** names the receiving project. A standalone Wanted Colors list has no project destination. Spot Read remembers the session on this Mac. Choose **Save Session…** to take a copy elsewhere or **Actions → New Session…** to start over.

### Compare a print with a wanted color

Choose **Compare with → Wanted Colors** and click **Add Wanted Color…**. Enter the name, Lab values, and measurement condition if supplied. **Use Reading** takes the latest sample average and its condition. Editing the numbers clears the condition.

![The Crimson target and measured sample differ by 9.7 ΔE00. The print is darker and less saturated.](Resources/Help/spot-wanted.png)

Select the color and measure your print. If you missed the selection, choose **Assign Last Color Reading…** and review the closest match. To move an earlier reading, select its row and check the number in the button title before confirming.

### Print and measure a wanted colors chart

Choose **Actions → New Chart from Wanted Colors…** and select an RGB printer profile. ArgyllCMS `xicclu` uses absolute colorimetric intent to estimate printer RGB values. Colors outside the gamut can still differ from your request.

1. Choose **Lay Out Chart…**. Print at actual size with color correction off in the printing app and driver. Applying the profile again changes the patch values.
2. Measure each named patch in Spot Read. To return later, choose **Compare with → Wanted Colors Chart…** and select the folder.
3. Check the destination before saving. If several projects share the folder, choose the project for this check.

If a Spot CSV is missing or changed, use **Locate…** to find the original. Lightpress keeps a same-named replacement and saves the verified recovery beside it. To add fitting patches to a profile, use [Refine](#checking-readings-and-refining-a-profile).

### Compare file RGB values

In the same dialog, choose **Compare file RGB values (0–255)** and set the image’s RGB space, rendering intent, and black point compensation. **Nearest RGB** shows the closest predicted values found in Lab space. Enter your own RGB values under **Your RGB for** to compare the predicted print with the wanted color.

## Practice without an instrument

1. Choose **Settings → Measuring → Simulated instrument** and select **X-Rite i1 Pro 3 Plus**. Use the default retry settings. In **Spot Read**, try **Nothing** under **Compare with**, then **Connect**. Follow the prompts, take two readings, and try **Compare Samples…**. Disconnect before scanning.
2. Download the [practice TI2](Resources/Help/practice-strips.ti2) and choose **File → Import → Target…**. Copy the file into a practice project. In **Measure & review**, select that reference and choose **Read Chart → Measure Without a Print Record**. Choose **M1**, click **Start**, and check for the simulator banner.
3. Follow the calibration prompt. In **Console**, send `x` each time the simulator asks for a strip. That key stands in for a physical pass **in the simulator only**. At row C, watch the automatic retry and send `x` again. At E, review the wrong-row warning, choose **Retry**, and read E again.
4. G reports an uneven patch. Wait until G is ready again, then choose **Skip Row**. Read H. When G returns, choose **Save Partial… → Save Partial Reading**. You should have 70 of 80.
5. Select the saved reading and choose **Continue Reading**. Keep the same settings, start the scan, and follow the calibration prompt. [Read G](Resources/Help/scan-resumed.png). The simulator repeats the uneven-patch exercise in a new session. Send `x` again when the retry is ready. Finish at 80 of 80 and check **Session history** for two attempts. Set **Simulated instrument** to **Off** before you connect a real reader.

<details>
<summary>Find the simulator and recognize a practice scan</summary>

![Settings shows Simulated instrument at the bottom of the Measuring pane.](Resources/Help/measuring-settings.png)

![The simulated i1 Pro 3 Plus asks for row A of an 80-patch chart. Row B is next.](Resources/Help/scan-row.png)

</details>

Simulated chart readings can stay in the project for practice. They can’t build profiles or supply saved checks. Simulated spot readings last for the session and can’t be saved to a project.

The [instrument capability summary](docs/argyll-reflective-instruments.json) covers ArgyllCMS 3.5.0. The simulator exercises the interface. It can’t confirm how a particular instrument behaves.

## Verification

See the [contributor guide](CONTRIBUTING.md#test-a-change) for focused checks, fixture requirements, and screenshot capture. [Report an issue](https://github.com/avi8or/LightpressPrinterProfiler/issues/new) with the app build, steps, expected result, and what happened. Remove personal filenames, paths, instrument serial numbers, and client artwork before sharing anything.

## Credits and license

Graeme Gill created [ArgyllCMS](https://www.argyllcms.com/). His [documentation](https://www.argyllcms.com/doc/ArgyllDoc.html) covers the tools and their options.

Lightpress Studios built this independent Mac interface, the project and revision history, patch allocation and Lightpress mix, the links between print records and scans, and the proofing tools. ArgyllCMS provides [`targen`](https://www.argyllcms.com/doc/targen.html), [`printtarg`](https://www.argyllcms.com/doc/printtarg.html), [`chartread`](https://www.argyllcms.com/doc/chartread.html), [`spotread`](https://www.argyllcms.com/doc/spotread.html), [`colprof`](https://www.argyllcms.com/doc/colprof.html), [`spec2cie`](https://www.argyllcms.com/doc/spec2cie.html), [`average`](https://www.argyllcms.com/doc/average.html), [`xicclu`](https://www.argyllcms.com/doc/xicclu.html), [`extracticc`](https://www.argyllcms.com/doc/extracticc.html), and [`tiffgamut`](https://www.argyllcms.com/doc/tiffgamut.html). Apple ColorSync performs proof transforms and profile predictions in Validate.

Lightpress Printer Profiler is licensed under the [GNU Affero General Public License, version 3 only](LICENSE) (AGPL-3.0-only). You may modify and redistribute it under those terms. It comes without warranty. The app includes the full text under **About Lightpress Printer Profiler → Read the license**. ArgyllCMS and its components retain their authors’ copyrights and license notices. Graeme Gill licenses the upstream documentation separately under the GNU Free Documentation License 1.3. See the [upstream notices](https://www.argyllcms.com/doc/ArgyllDoc.html).
