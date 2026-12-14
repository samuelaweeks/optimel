# Optimel — fork plan

A fork of [ImageOptim/ImageOptim](https://github.com/ImageOptim/ImageOptim), aimed at creative professionals.

*Written 2026-12-14, from upstream `main` (last commit 2026-07-13), 203 open issues and 12 open PRs.*

---

## Where upstream stands

- Upstream still gets occasional merges (an E-core scheduling fix in July 2026, an Xcode build fix in May 2026). The last release is 1.9.3 from 2023, and there are no native Apple Silicon builds.
- The maintainer's long-term plan (#354, "ImageOptim2") is a rewrite. The current Mac app is not getting new features.
- One contributor (**kristofferR**) has done most of the modernisation already. Seven stacked PRs (#472 → #478, plus a test-corpus PR in their fork) cover Jpegli, AVIF, JPEG XL, SVGO v4, mainline gifsicle and removing dead tools. All were tested on Xcode 27 / macOS 27, and none has been reviewed upstream yet. **This is the base the fork should use.**
- Another contributor (**happyarts**) has three small PRs (#469, #470, #471) that fit on top: a security update for libpng and zlib, a build fix and lossless WebP.

---

## Phase 0 — Fork setup (do first)

| Task | Why |
|---|---|
| ✅ Fork upstream, then merge `kristofferR/ImageOptim:pr/format-tests`, the top of the stack. It contains #472–#478 plus the codec test corpus | It gets every format and codec modernisation in one go, already reviewed in their fork and passing 46/47 corpus tests |
| ✅ Rename the app to **Optimel** (`com.samuelaweeks.optimel`) and point the Sparkle `SUFeedURL` at `https://optimel.netlify.app/appcast.xml`. *Still to do: a new icon, and translated Help pages* | If the feed isn't replaced, the upstream appcast could "update" users back to ImageOptim. "ImageOptim" is also the original author's project name |
| ✅ Set `LSMinimumSystemVersion` / deployment target to **macOS 14** | Xcode 27 rejects anything below 12.0 (#467). Version 14 is needed for native inspector sidebars (`NSSplitViewItem(inspectorWithViewController:)` / SwiftUI `.inspector`) |
| Keep the build **universal** (arm64 + x86_64) for now | Intel Macs still run macOS 26. The PR stack already builds universal libraries |
| Apply #469 (pngout codesign identity) and sign and notarise with your own Developer ID | Without #469, the build fails on any machine that doesn't have upstream's certificate |
| ✅ **PNGOUT replaced with OxiPNG's Zopfli mode** (#457) | Details in "PNGOUT replacement" below |
| Set up GitHub Actions on a macOS runner: build, unit tests, `tests/codec-corpus.sh` | Every codec change can break images without anyone noticing, so the corpus test is the safety net |
| Keep GPL-2.0 `LICENSE`, credits and published source | Required by the licence |
| New UI code in **Swift/SwiftUI**, hosted in the existing ObjC/XIB app | The backend stays ObjC. New panels are much faster to build in SwiftUI |

---

### PNGOUT replacement

PNGOUT was ImageOptim's slowest, strongest PNG pass. It is a custom deflate compressor that runs at the "Extra" and "Insane" levels. It's closed-source freeware from one author, it was bundled only as an x86_64 binary, and it needed Rosetta, which is being phased out.

**Replacement: [OxiPNG](https://github.com/shssoichiro/oxipng) in Zopfli mode** (`-o max --fast --zopfli`).
- **Already bundled.** No new dependency: the same Rust binary, built universal for arm64 and x86_64.
- **Actively maintained.** OxiPNG has about 4.4k stars and regular releases (v10.0 Dec 2025 → v10.2.1 Sep 2026). It's the PNG optimiser used by Squoosh and many build pipelines. Its Zopfli support uses the `zopfli` crate from the zopfli-rs project, a Rust version of Google's Zopfli. Zopfli usually matches or beats PNGOUT's compression.
- **Updated OxiPNG from 9.0.0 (2023) to v10.2.1.**
- **Behaviour:**
  - A second OxiPNG pass using Zopfli runs at effort level ≥ 4 (the old PNGOUT threshold).
  - It does 15, 30 or 60 Zopfli iterations depending on the level (a third of that for large files), with a time limit.
  - It runs alongside the normal OxiPNG pass, and the smaller result wins.
  - It can be toggled with the "OxiPNG Zopfli" tool checkbox (`OxiPngZopfliEnabled`).
- **Considered and rejected:** ECT (Efficient Compression Tool). It's very strong, but its last release was in Jan 2024 and it has one maintainer. Standalone zopflipng (Google) is effectively unmaintained, which is why #472 removed it.
- **Also changed:** OxiPNG's `--alpha` option, which changes the colour of fully transparent pixels, now **only runs when lossy is on**. Before, it always ran, which damaged sprite sheets, masks and texture data (#199).

---

## Phase 1 — Upstream PRs to adopt

| PR | What it does | Verdict |
|---|---|---|
| **#474** | **MozJPEG → Google Jpegli** (standalone `google/jpegli`) for jpegtran and jpegoptim | ✅ **Adopt.** Resolves #439. Also replaces Guetzli (#194, #259, #218), since Jpegli gets similar results far faster |
| #472 | Remove Guetzli, SVGCleaner, Zopfli | ✅ Adopt. Fixes SVGCleaner breaking SVGs (#362, #309, #265) and the Zopfli build bugs (#153, #342). ⚠️ The speed levels assume Zopfli exists (`level < 4` turns PNGOUT off when Zopfli is enabled), so their meaning needs re-deriving after this (see 2b) |
| #473 | Archived giflossy → mainline gifsicle 1.96 | ✅ Adopt. Check that #244 (looping GIF stops looping) doesn't recur |
| #475 | AVIF recompression (libavif 1.4.2) | ✅ Adopt. Its safety rules are good: it skips files with animation, gain maps or transforms |
| #476 | JPEG XL recompression (libjxl 0.12) | ✅ Adopt |
| #477 | SVGO v1 → v4 | ✅ Adopt. SVGO v4 no longer removes `viewBox` by default, which probably fixes **#298**. Also replaces #468 (svgo build failure) |
| #478 | AVIF and JXL quality sliders in Preferences | ✅ Adopt, but in 2a these controls move into the sidebar |
| kristofferR#11 | Format detection tests + real-file codec corpus | ✅ Adopt and run in CI |
| **#470** | libpng 1.4.5 (2010!) → 1.6.58, zlib → 1.3.2, pngcrush, advancecomp 2.6 | ✅ **Adopt — security.** libpng parses every file users drop in. Also covers #294 (an advancecomp CVE) |
| #471 | Lossless WebP recompression (`cwebp -z 9 -exact`) | ✅ Adopt (#406, #419). Expect conflicts in `File.m`/`Job.m` file-type handling with #475/#476, so merge it last |
| #469 | Configurable pngout codesign identity | ✅ Adopt (2 lines) |
| #462 | "Enhance GUI" (status column showing the current tool) | ⚠️ **Don't merge.** It quietly hardcodes `ARCHS = arm64` in 15 projects. Borrow the `TaskStateCell` and current-tool-name idea for the progress work in Phase 3 |
| #459 | "Release v1.9.5" | ❌ **Reject.** It has 33k lines, committed `.o` files and `config.log`, and conflicts. Everything useful in it is covered by #470 |

---

## Phase 2 — Your upgrades

### 2a. Quality and speed controls in a right-hand sidebar

**What happens now:** the lossy toggle, quality per format and the speed slider are in Preferences, two windows away. The main window only shows a small "Quality: 80%" label. This is also the oldest UX complaint upstream (#17, 64 comments; #173, #335).

**Plan:**
- Add a toggleable inspector on the right of the main window (toolbar button plus **⌥⌘I**). Whether it's open is remembered between launches.
- Sections, top to bottom:
  1. **Output**: the save mode, folder and suffix from 2c and 2d. This goes first because it matters most for safety.
  2. **Quality**: a lossy on/off toggle and one slider per format (JPEG, PNG, GIF, WebP, AVIF, JXL), each with its percentage. A format's slider only shows if that format is enabled.
  3. **Effort**: the speed control with descriptions (2b).
  4. *(Later)* **Metadata**: quick toggles for keeping colour profiles, copyright and location (see Phase 4).
- Bind the controls to the **same `NSUserDefaults` keys** as today (`LossyEnabled`, `JpegOptimMaxQuality`, `PngMinQuality`, `GifQuality`, `AdvPngLevel`, plus the new AVIF/JXL keys). The CLI, the Finder extension and `SharedPrefs.m` (the app-group defaults) then keep working with no extra changes.
- Changing a setting affects files queued after the change. If finished files exist, show an inline "Settings changed — **Re-optimize all**" button. In output-folder mode this re-runs **from the originals**, so lossy settings can be tried repeatedly without losing quality each pass (see 2c).
- Preferences keeps only rarely changed options: which tools are enabled, how many files run at once, and low CPU priority.
- Upstream's main objection to a persistent lossy setting (#17) was that people forget it's on. A sidebar that's always visible solves that, so the lossy setting can safely **persist between launches**.

### 2b. Explain the optimisation speed options

**What happens now:** the section is called "Optimization Speed", the slider is called "Optimization level", and it runs Fast → Insane with no explanation. People can't tell whether "Insane" means the speed or the compression (#263). There's also a hidden quirk: this one `AdvPngLevel` value is reused for every tool (`Job.m:566`), and in practice it **mostly affects PNGs**.

**Plan:**
- Rename it **"Compression effort"**: *Faster ← → Smaller files*.
- Show one line of text under the slider that changes with the selected step. Draft copy, to be confirmed with real measurements:
  - **Fast**: "One quick pass. Best for previews and very large batches."
  - **Normal**: "Balanced. Tries several PNG strategies. Recommended."
  - **Extra**: "Tries more strategies. Usually a few % smaller; noticeably slower on PNGs."
  - **Insane**: "Exhaustive. Can take minutes per large PNG for typically <2% extra savings."
- Add a small note: *"Mostly affects PNG. JPEG, GIF and SVG are always fast."*
- **Before writing the final copy:** run the codec corpus at each level after #472 lands, and record the time and size for each step. Put the real numbers in the help text (for example "~3× slower than Normal").

### 2c. Save to a new folder, as the default

**What happens now:** every optimised file **replaces the original**, and the original goes to the Trash. Many people don't realise this (#413). It also causes the most serious open bug: **files go missing** (#442, #443, #412, #421). The cause is in `Job.m -saveResult`:
1. It renames the original to a hidden temp name (`.<name>~imageoptim.<ext>`),
2. copies it back,
3. writes the new data into the hidden file,
4. moves the original to the Trash,
5. renames the hidden file back.

That's five non-atomic steps. Several early `return NO` exits leave the user's image only as a hidden dotfile or only in the Trash. That matches what one reporter saw: "files don't get deleted, but instead get renamed to dot/hidden files". (Separately, the "Detected path is inside Dropbox" warning is logged for every file.)

**Plan:**
- New setting `OutputMode`:
  - **`folder`** *(default)*: write to an `Optimized` folder. Originals are never touched.
  - **`alongside`**: write next to the original with a suffix (2d). Originals are never touched.
  - **`replace`**: the old behaviour (originals go to the Trash). Clearly labelled *"Replace originals (moves originals to Trash)"*.
- **Default (decided): an `Optimized` folder inside the images' own folder.**
  - If you drag images from `Images/`, the results go to `Images/Optimized/`.
  - The folder is **created if it doesn't exist**, and reused if it does.
  - Files dropped from different folders each go to their own folder's `Optimized/`.
  - If you drag the **folder itself** (`Images/`), the results go to `Images/Optimized/`, with any subfolders mirrored inside it (`Images/Raw/a.png → Images/Optimized/Raw/a.png`). You get one tidy output folder instead of an `Optimized/` scattered through every subfolder.
- Output location choices in the sidebar's Output section (2a):
  1. **Optimized subfolder** *(default)*. The folder name can be changed (default `Optimized`).
  2. **Custom folder…** picks a fixed folder, which then becomes the default until changed. It's saved as a security-scoped bookmark so it keeps working if sandboxing is added later. Recent custom folders appear in the menu.
  3. **Ask each time** shows a folder picker when a batch starts. It opens at the last folder used.
  4. **Next to originals (with suffix)**: the `alongside` mode above.
  5. **Replace originals**: the `replace` mode above.
  - Whichever option is selected stays as the default between launches. Holding ⌥ while dropping files asks for a folder for just that batch, without changing the default.
- Safety rules:
  - `DirScanner` must **skip the output folder** so outputs never get optimised again (otherwise you get `Optimized/Optimized/…`).
  - Writes are atomic: write to a temp file in the destination folder, check its size and that it decodes, then `rename` it into place.
  - Mark outputs with an extended attribute (`com.optimel.output`). Re-running a batch overwrites earlier **Optimel outputs**, but **never overwrites someone else's file**. A name clash with a foreign file gets auto-numbered (`photo 2.jpg`).
  - Files that are "already optimal" are still **copied** to the output folder (option, on by default), so the output folder is a complete set that can be handed straight to a client.
  - "Preserve dates" and "Preserve permissions" apply to the new file.
- Changes to the job model:
  - `Job` gets separate `sourceURL` and `outputURL` (today `filePath` is both).
  - In non-replace modes, **"Again" and "Re-optimize" always start from the source file**, never from the last output.
  - "Revert" becomes "Delete output".
- **Also fix replace mode properly:** use `NSFileManager replaceItemAtURL:` (on APFS this is a clone plus an atomic swap), and only move the original to the Trash after the new file has been checked. That should close #442 and #443 for people who keep using replace mode.
- First-run notice for upgrading users: *"Optimel now saves to a new folder. Your originals are no longer modified."* with a button to switch back.
- Check the Finder extension (`ImageOptimize.appex`), Services and the CLI: they must all respect `OutputMode`.

### 2d. Custom filename suffix, remembered

**Upstream requests:** #295 ("[filename]-optim.[ext]"), #279.

**Plan:**
- A `Suffix` text field in the Output section with a live preview: `hero.jpg → hero-web.jpg`.
- **The last suffix you used is remembered** (`OutputSuffix` in defaults), plus a dropdown of the **5 most recent** (`OutputSuffixHistory`).
- Default values:
  - `folder` mode: empty, so names stay the same in the new folder (any suffix is optional).
  - `alongside` mode: `-min`. A suffix is required here, so an empty field isn't allowed.
- Rules:
  - Remove `/` and `:`, and trim whitespace.
  - Insert the suffix **before a retina marker**: `icon@2x.png → icon-min@2x.png`, so `@2x` asset naming keeps working.
  - Treat compound extensions sensibly (`.9.png` from #320, `.tar.gz`-style names).
- Later: placeholders such as `{quality}`, `{width}`, `{format}` and `{date}`, plus an optional "web-safe filenames" setting (lowercase, hyphens, no accents) from #279.

---

## Phase 3 — Open bugs and fixes worth taking on

Ordered by impact. ★ marks the ones that matter most to photographers and designers.

| # | Problem | Fix |
|---|---|---|
| **#442 #443 #412** | Originals disappear or get hidden | Non-atomic save, covered in 2c |
| ★ **#479** | **HDR gain maps are stripped** (iPhone HDR, Android Ultra HDR, Adobe/ISO 21496-1). The MPF header is left pointing past the end of the file, so the photo shows as SDR everywhere | Detect MPF/`hdrgm` XMP. Split off the secondary image, optimise only the main JPEG, then put the gain map back and fix the MPF offsets. Until that's built, **skip** these files and show a warning |
| ★ #96 #163 #410 #179 | Colours shift after optimising, because ICC profiles, gamma and gamut info get stripped together with other metadata | Make "keep colour profile" its own setting, **on by default**, and never strip a profile that isn't sRGB. Details in Phase 4 |
| ★ #132 #82 | Images come out rotated when EXIF data is stripped | When the orientation tag is about to be removed, apply the rotation first (jpegtran `-rotate -perfect`), or keep the tag |
| ★ #429 | Location data from Photos is stripped even with stripping off | Covered by the metadata settings in Phase 4 |
| #298 | `viewBox` stripped from SVGs | Check it's fixed by SVGO v4 (#477) |
| #244 #267 | Looping GIF stops looping; APNG animation is removed | Add regression files to the codec corpus. Don't touch APNG until it's properly supported |
| #464 #438 #465 | CLI can't enable lossy; it can't run with no window | Add CLI flags (`--lossy`, `--quality`, `--output-dir`, `--suffix`) and a "no window" run mode that works from Hazel and scripts |
| #263 | Speed setting is confusing | Covered in 2b |
| #413 #411 | Users don't know originals go to the Trash | Covered by the default change and labels in 2c |
| #188 #392 #234 #248 | No clear list, cancel or pause | Add Clear list (⌘⌫), Stop, and Pause/Resume for the queue |
| #119 #315 #236 #447 | No overall progress | Show a progress bar or percentage plus the current tool's name per row (borrowed from #462) |
| #440 #445 #313 | CPU use and core count | #466 already fixed E-core pinning. Expose "Files at once" and "Low priority" in Preferences |
| #200 #191 #207 | SVGO is turned off when Node isn't found | Bundle Node or a standalone SVGO build, or show clearly where Node was looked for |
| #437 | German settings translation | Fix strings in the localisation pass |

---

## Phase 4 — Suggested upgrades for creative professionals

Grouped by what each one solves. **Bold** items are the highest value for the effort.

### Trust: "Did it hurt my image?"
1. **Before/after compare view.** Shows original and output with a split slider and an A/B flicker toggle (spacebar), at 100% and 200% zoom, plus a size readout. This is what makes lossy settings feel safe enough to use.
2. **Quality score per file.** Run SSIMULACRA2 or Butteraugli on each result and flag any file that falls below a threshold, so one bad file in a batch of 500 gets noticed.
3. **"Visually lossless" quality targets.** Jpegli and libjxl both accept a Butteraugli *distance*. Offer named levels instead of raw percentages: *Archival* (d0.5), *Visually lossless* (d1.0), *Web* (d1.5–2), *Thumbnail* (d3). Raw percentages stay available as an advanced option.

### Colour and metadata done properly
4. **Separate metadata settings** (replacing the single "strip all" checkbox):
   - Keep **colour profile** (on)
   - Keep **copyright, creator and contact** (IPTC/XMP), on
   - Keep **orientation**, or apply it to the pixels
   - Strip **GPS** (on)
   - Strip **camera, serial number and lens details** (on)
   - Strip **embedded thumbnails and previews** (on)

   This fixes #163, #410 and #429, and photographers no longer lose their copyright info.
5. **Add copyright and creator info on export.** Write a creator, copyright and URL into every output. It's a lightweight form of attribution that doesn't touch the image.
6. **Colour conversion on export.** Display P3, Adobe RGB and ProPhoto images can be converted to sRGB for the web, or kept with their profile embedded. Warn about CMYK JPEGs, which browsers display incorrectly.
7. **Keep HDR intact.** Gain-map JPEGs (#479), HDR AVIF and HDR JXL, which matter more now that HDR photos are common on phones and the web.

### Export, not only compression
8. **Resize on export**: by long edge, by width, by percentage, or as **@1x/@2x/@3x** sets made from one master image. Use high-quality resampling with optional sharpening after resizing (#202, #232).
9. **Convert to another format on export**: JPEG, PNG, WebP, AVIF or JXL, plus a *"smallest that still looks right"* option. Also accept **HEIC, HEIF, TIFF, BMP and RAW previews** as input, read via ImageIO (#219, #240, #215, #216, #350). Image files only: no PSD or other document formats (decided 2026-12-14).
10. **Target file size**: "Make every file under 500 KB". Optimel searches for the highest quality that fits, which is useful for portfolio sites, competition entries, email and marketplaces (#441).
11. **Presets**: named bundles of output mode, format, quality, resize, metadata and suffix. Examples: *Client proof*, *Web hero*, *Instagram*, *Archive (lossless)*. Choose one from the sidebar, and **share them as files** with a studio team.

### Fitting into existing workflows
12. **Watch folders** (#162): point Lightroom, Capture One, Figma or Photoshop exports at a folder, and Optimel optimises whatever lands there into the output folder.
    - **Multiple watch folders**, managed as a list. Each folder can have its own output location and settings (preset).
13. **Shortcuts and App Intents** (#364, #351), a **Finder Quick Action** (#328) and a **Share menu extension** (#336), so optimising can be part of automations.
14. **Drag results out** of the file list straight into Figma, WordPress, Slack or email. The output file is what gets dragged.
15. **Batch report**: export a CSV or copy a summary (files, before/after sizes, total saved) to send to a client or developer (#206).

### Not damaging working files
16. **Detect editable files and leave them alone by default.** Examples include Fireworks/Adobe data in PNGs, Illustrator/Inkscape editing data in SVGs, and 9-patch PNGs (#320). Lossless transparent-pixel data matters too: use `-exact` for WebP, and stop OxiPNG/Zopfli from clearing hidden colour in transparent pixels when lossy is off (#199, flagged in #471).
17. **Animation support**: APNG optimisation (#104, #267), and GIF → animated WebP/AVIF conversion, which is often 5–10× smaller.

### Suggested order for Phase 4
1. Metadata settings (4) and HDR (7), because they protect images
2. Compare view (1)
3. Resize and format conversion (8, 9)
4. Presets (11)
5. Watch folders and Shortcuts (12, 13)
6. Everything else

---

## Deliberately out of scope (for now)

- **Windows/Linux ports, or an Electron rewrite** (#291, #349, #354): this stays a native Mac app.
- **Optimising images inside PDFs** (#49, #317, #452): high risk of corrupting documents. Maybe later via qpdf.
- **ZIP / Sketch archives** (#36, #187): niche.
- **ECT, pngwolf, DeFluff, Crunch** (#151, #261, #156, #148, #258): OxiPNG and the newer codecs cover most of the gain. Revisit with corpus numbers.
- **GPU acceleration** (#427): the encoders don't support it in a useful way.

---

## Milestones

| Milestone | Contents | Result |
|---|---|---|
| **M0** | Phase 0 + Phase 1 merges, CI green | An Optimel build that runs, with Jpegli/AVIF/JXL/WebP and native Apple Silicon support |
| **M1** | 2c output folder + atomic save, 2d suffix | **Safe by default.** Ship this first |
| **M2** | 2a sidebar + 2b effort descriptions, CLI flags, clear/stop/progress | The everyday UX |
| **M3** | HDR gain maps, colour profiles, rotation, metadata settings | Trusted by photographers |
| **M4** | Compare view, resize, format conversion, presets | Export features for creatives |
| **M5** | Watch folders, Shortcuts, Quick Action, Share extension, reports | Workflow integration |

## Progress

- **M0 — done** (PR #1). Builds on Xcode 27 as a universal app. PNGOUT is replaced by OxiPNG Zopfli.
- **M1 — done** (PR #2). Saves to an `Optimized/` folder by default, with atomic writes and a suffix.
- **M2 — done** (PR #3). Settings sidebar, explained effort levels, CLI options, Pause/Stop/Clear.
- **M3 — metadata done** (PR #4):
  - **How it works.** The optimisers now strip everything. A final pass then puts back what the user chose, copied from the original: segments and chunks are spliced, with no re-encode.
  - **Sidebar toggles:**
    - colour profile (on)
    - copyright & captions (on)
    - camera & capture details (off)
    - location (off)
  - **Always kept:** orientation, resolution (DPI) and HDR content.
  - **Always removed:** thumbnails, maker notes, serial numbers, edit history and app-private data.
  - **Fixes rotation loss** (#132, #82): orientation is never stripped.
  - **Location data** (#429) is off by default, and is kept only when chosen.
  - **HDR gain maps** (#479): ISO 21496-1, Ultra HDR and Apple JPEGs keep their gain map, with the MPF offsets rewritten. Motion Photos keep their video.
  - **APNG** (#104, #267): detected. Only OxiPNG runs on it; Pngquant, Pngcrush and AdvPNG would flatten it to one frame.
  - **AdvPNG and Pngcrush** sit out when a colour profile is being kept. They used to "win" just by dropping it.
  - **WebP** keeps Exif/XMP only when every category is kept, because cwebp can't filter them. AVIF and JPEG XL are unchanged.
  - **CLI:** `--metadata profile,copyright,camera,location|all|none`.
- **M3 follow-up — done** (PR #5):
  - CMYK JPEGs get a note in the tooltip and the CLI output. So do JPEGs whose HDR gain map was kept.
  - Preferences is rebuilt in SwiftUI as "Settings":
    - every tool is grouped by format and has a description, and WebP gets a toggle
    - "Saving" options
    - no leftover gaps
  - SVGO finds Node.js (#200, #191) in Homebrew, MacPorts, nvm, Volta, fnm, asdf, mise, nodenv and the login shell's PATH. A custom path can be chosen. A missing Node.js is reported instead of failing silently.
  - Baking rotation into JPEG pixels is left out on purpose: orientation is always kept now, so photos display correctly.

## Decisions (2026-12-14)

1. **Name: Optimel.**
   - Private repo: `github.com/samuelaweeks/optimel`.
   - Netlify site `optimel` (https://optimel.netlify.app) hosts the website and the update feed (`website/`).
2. **Minimum macOS: 14.**
3. **PNGOUT** is replaced by OxiPNG's Zopfli mode (see above).
4. **Default output:** an `Optimized/` folder inside the source folder, created if it doesn't exist. Custom folder and Ask each time are options too.

5. **Optimel is a standalone app for creatives** (2026-12-14).
   - No web-service or API features. People who need an API can use ImageOptim's.
   - So the **"ImageOptim API" menu item is removed**.
   - The **"Donate" menu item is changed** to point at Optimel's own page. The target is to be decided with the website; credit upstream ImageOptim there.
6. **Input formats:** image files only (JPEG, PNG, GIF, SVG, WebP, AVIF, JPEG XL, plus HEIC/HEIF, TIFF, BMP and RAW previews for conversion). No PSD or other document formats.

## Still open

- **Distribution signing.** Only an *Apple Development* certificate is installed, which is fine for local builds. Notarised downloads for other people need a paid Apple Developer Program membership and a **Developer ID Application** certificate.
- **Sparkle updates.**
  - Upstream's update keys have been removed, and automatic update checks are off.
  - Before the first release: generate our own EdDSA key with Sparkle's `generate_keys`, and add `SUPublicEDKey`.
  - Longer term: replace the vendored Sparkle 1.x fork with Sparkle 2 (Swift Package Manager). That also removes the `scripts/build.sh` workarounds for the old project's signing team and macOS 10.15 target.
- **GPL source availability.** Once builds are given to anyone, the source must be available to them: make the repo public at release, or publish source archives.
