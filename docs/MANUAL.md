# Plugin Organizer manual

*by Retromade*

Plugin Organizer tidies FL Studio's long plugin list into folders by **category** (EQ, Reverb, Synth…) and by **manufacturer** (FabFilter, Waves…). It also shows which plugins your songs use and how much disk space each one takes.

**Contents**

1. [Install](#1-install)
2. [First start](#2-first-start)
3. [Organize your plugins](#3-organize-your-plugins)
4. [Categories](#4-categories)
5. [See which plugins your songs use](#5-see-which-plugins-your-songs-use)
6. [See what takes space](#6-see-what-takes-space)
7. [Remove plugins you don't use](#7-remove-plugins-you-dont-use)
8. [Find your way around](#8-find-your-way-around)
9. [Folder names](#9-folder-names)
10. [Updates](#10-updates)
11. [Is it safe?](#11-is-it-safe)
12. [Questions](#12-questions)
13. [For developers](#13-for-developers)

---

## 1. Install

1. Download **Plugin-Organizer.dmg** from the [latest release](https://github.com/Retromadee/plugin-organizer/releases/latest).
2. Open it and drag **Plugin Organizer** onto **Applications**.
3. The first time you open it, macOS blocks it because Apple hasn't checked the app (it isn't notarized). Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**, then **Open**.

You need macOS 13 Ventura or newer, on Apple silicon or Intel.

## 2. First start

The app finds FL Studio's plugin list on its own. If FL Studio keeps it somewhere unusual, click **Choose…** and pick the **Plugin database** folder.

Use the switch at the top of the sidebar to choose what you work on:

- **Effects:** your mixing plugins.
- **Instruments:** synths, samplers, drums and other sound sources.

Each has its own folders in FL Studio.

## 3. Organize your plugins

1. Choose which plugins to work with (top right):
   - **My Effects folder:** the plugins already in your FL Studio list.
   - **All installed effects:** every plugin FL Studio has found.
2. Look at the **Status** column:
   - **Green, "In category":** the plugin is in at least one category folder. Hover over it to see which ones.
   - **Red, "No category":** the plugin isn't in any category folder yet.
3. Click **Organize**. To organize only some plugins, select them first.
4. A list shows which plugin goes into which folder. Untick anything you don't want, then confirm.
5. Restart FL Studio, or refresh its plugin browser, to see the new folders.

**Needs a check** in the sidebar lists every plugin that still needs you: ones with no category yet (red), and ones the app wasn't sure about. Drag them onto a category, your own or a built-in one, and they leave the list.

### New plugins

Installed a new plugin? Open FL Studio so it can scan it, then click **Rescan** at the top of the app (or press ⌘R).

- New plugins appear under **New** in the sidebar, with a **New** tag. Drag them onto a category to put them in your folders.
- If FL Studio hasn't scanned a plugin yet, a blue bar tells you. In FL Studio, open **Options → Manage plugins**, click **Find installed plugins**, then click **Rescan** here.
- Don't want a plugin in your folders? Right-click it and choose **Dismiss from New**.

## 4. Categories

A plugin can be in more than one category. A channel strip, for example, can be in both **Dynamics** and **EQ**.

**Change a plugin's categories:** right-click it and choose **Edit…**. Tick the categories you want and click **Save**. The plugin moves into those folders straight away. The manufacturer comes from the plugin itself, so you can only fill it in when the app couldn't find it.

**Drag plugins onto a category:** drag one plugin, or a selection of several, onto a category in the sidebar. You can drop them on the **Categories** section or on a category folder under **By Category**. They're added to that category and copied into its folder. Plugins already in a category keep it. For a plugin with no category yet, the one you drop it on replaces the app's suggestion.

**Make your own category:** under **Categories** in the sidebar, click **New Category**, type a name and press Return. Then drag plugins onto it. To remove a category of your own, right-click it while it's still empty and choose **Remove Category**.

## 5. See which plugins your songs use

Click **Project folders** in the sidebar and add the folders where you keep your songs, or click **Find Automatically**. The app reads projects from:

- FL Studio
- Pro Tools
- Logic Pro
- Ableton Live

It only reads your projects. It never changes them.

Two columns then fill in:

- **Used in:** how many songs use the plugin. Click the number to see the songs, grouped by app. Autosaves and backups count as part of their song, not as extra songs.
- **Last used:** when you last saved a song that uses it.

In the sidebar, **Most used**, **Rarely used** and **Not in any project** filter the list, and **DAWs** shows the plugins used in each app.

**Not in any project** means the plugin wasn't found in the projects the app can read. Projects stored only in iCloud and not downloaded to your Mac aren't read, and neither are projects in folders you haven't added.

## 6. See what takes space

The **Size** column shows how much disk space each plugin's files take, with all formats counted together (VST3, AU, VST, CLAP and AAX).

To find the big ones, click **Size** to sort, or choose **Largest (100 MB+)** in the sidebar.

Good to know:

- **Waves** plugins show the size of their own files. The shared WaveShell file isn't counted.
- **Shared files:** when two plugins use one file, both show its size. Hover over the size to see what it's shared with. The total counts the file once.
- **Built-in** means the plugin is part of FL Studio and has no files of its own.
- **Not installed** means FL Studio still lists the plugin, but its files aren't on your Mac.
- **Sample libraries** a plugin keeps elsewhere aren't included.

## 7. Remove plugins you don't use

Select the plugins, then right-click and choose **Remove…**. You can:

- **Remove from FL Studio's lists:** the plugin disappears from your folders but stays installed.
- **Uninstall:** the plugin's files are removed, and the app shows how much space you get back. Its Pro Tools version is removed only if you tick the option for it.

You always see the exact list of files first. Everything goes to the **Trash**, so you can get it back with **Put Back**.

Some plugins can't be uninstalled here:

- plugins that share one file with others, such as Waves;
- plugins built into FL Studio.

Use the maker's own uninstaller for those.

## 8. Find your way around

**The sidebar** has these sections:

- **Library**
- **Usage**
- **DAWs**
- **Storage**
- **Formats**
- **Categories**
- your **folders**

Drag a section's title to move the section, and click a title to fold it away.

**The list:** click any column header to sort by it. **List View** and **Grid** change the layout.

**Selecting** works like Finder. Clicking a plugin only selects it, and editing is in the right-click menu.

| Do this | To |
|---|---|
| Click | Select one plugin |
| ⌘-click | Add to the selection |
| ⇧-click | Select a range |
| ↑ ↓ (← → in Grid) | Move through the list. Hold ⇧ to extend the selection |
| ⌘A | Select all |
| Esc | Clear the selection |

## 9. Folder names

The two main folders are called **By Category** and **By Manufacturer**. To use other names, click **Folder names** in the sidebar. If you've already built folders with other names, type those names so the app recognises your layout.

If a name in the settings doesn't match any folder you have, an orange bar appears above the list. Until you fix it, organized plugins look unorganized. Click **Folder names…** in the bar to fix it.

## 10. Updates

The app checks for a new version each time you open it, and every few hours while it stays open. When there is one, an **Update to …** button appears in the top bar, next to the search field. Click it, then **Install and Relaunch**: the app downloads the new version, replaces itself and reopens. To check yourself, choose **Plugin Organizer → Check for Updates…**.

The check only asks GitHub for the newest version number. Nothing about you or your plugins is sent.

## 11. Is it safe?

- The app only **adds small shortcut files** (FL Studio presets) to your folders. It never changes the plugins themselves.
- It doesn't overwrite your existing folders or move what you've already sorted.
- Anything it removes goes to the Trash.
- **Undo last run** takes back only the last organize or drag, after asking. Click it again to go back further. An edit that moves a plugin out of a category isn't part of this: its old copy is in the Trash. Everything filed before version 1.3 counts as one run.

## 12. Questions

**A plugin is in the wrong category.**
Right-click it, choose **Edit…** and fix it, or drag it onto the right category. The app remembers your changes.

**FL Studio doesn't show the new folders.**
Restart FL Studio, or refresh its plugin browser.

**A song isn't counted.**
Check that its folder is listed under **Project folders**. Songs stored only in iCloud and not downloaded to your Mac aren't read.

---

## 13. For developers

### How the app decides

For each plugin it uses the first rule that gives an answer:

| | Manufacturer | Category |
|---|---|---|
| 1 | Your own edits | Your own edits |
| 2 | The folder it's already in | The folders it's already in |
| 3 | Built-in list of known plugins | Built-in list of known plugins |
| 4 | The vendor FL Studio recorded | The plugin's VST3 / Audio Unit metadata |
| 5 | Common name prefixes | Words in its name (`comp`, `verb`, `eq`…) |
| 6 | `Unknown` | `Effect` (or `Instrument`) |

To add a missing plugin, edit [`data/known-plugins.json`](../data/known-plugins.json) and open a pull request.

### Command line

Each release includes `fl-organize`, in **Plugin-Organizer-CLI.zip**:

```sh
fl-organize                         # preview
fl-organize --apply                 # organize
fl-organize --instruments --apply   # instruments instead of effects
fl-organize --installed --apply     # every scanned plugin
fl-organize --new                   # what you've just installed
fl-organize --new --apply           # put the new ones in folders
fl-organize --only "Pro-Q 4" --apply   # just this plugin
fl-organize --undo                  # take back the last run (asks first)
fl-organize --list
fl-organize --usage --projects ~/Music/Projects
fl-organize --sizes
fl-organize --category-folder "FX Types" --manufacturer-folder "Brands" --apply
fl-organize --help
```

It uses the edits and folder names you saved in the app. Removing and uninstalling plugins is only in the app. To pass your own corrections, use `--overrides corrections.json`:

```json
{ "My Plugin": { "categories": ["EQ", "Dynamics"], "manufacturer": "Acme Audio" } }
```

### Build from source

You need Swift 5.9 or newer, from Xcode or the Command Line Tools.

```sh
git clone https://github.com/Retromadee/plugin-organizer.git
cd plugin-organizer
./scripts/build-app.sh   # dist/Plugin Organizer.app, the DMG and fl-organize
swift run selftest       # quick tests, no Xcode needed
swift test               # full tests (need Xcode; run on GitHub)
```

After you edit `data/known-plugins.json`, run `python3 scripts/gen-known-plugins.py` to regenerate the table.
