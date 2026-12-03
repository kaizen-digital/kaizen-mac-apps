# Kaizen Mac Apps

**Free Mac apps and games. No ads, no tracking, no accounts.**

Made by [Kaizen Digital Media](https://kaizendigitalmedia.co.in), a design and software studio in New Delhi.

[Website](https://kaizendigitalmedia.co.in) · [Download apps](../../releases) · [How to install](#how-to-install) · [Privacy](PRIVACY.md) · [Report a bug](../../issues/new/choose)

---

## Why these apps

Most free apps pay for themselves with your attention and your data. These don't. We build them for our own Macs first, then share them.

- **No ads.** No banners, no pop-ups, no upsells.
- **No tracking.** No analytics, no crash reporters, no third-party SDKs that phone home.
- **No accounts.** Open the app and use it.
- **Your data stays on your Mac.** Saves and settings live in your user folder and nowhere else.
- **Native and small.** Written in Swift for macOS, universal for Apple Silicon and Intel, a few megabytes each.
- **Free.** No trials, no paid tiers, no locked features.

Read the full [privacy policy](PRIVACY.md).

## Apps

| | App | What it is | Works on | Download |
|---|---|---|---|---|
| <img src="apps/runway/icon.png" width="48" alt=""> | **Runway** | A business-sim game: start a company in a spare room, run it with a team of bots, and grow it into an HQ | macOS 14+ · Apple Silicon and Intel | [**v1.3**](../../releases/tag/runway-v1.3) |

<p><img src="apps/runway/home.png" width="816" alt="Runway home screen"></p>

More apps are coming. To get a notification when they land, click **Watch → Custom → Releases** at the top of this page.

Every release on the [Releases](../../releases) page has:

- the `.dmg` to download
- what the app does and which Macs it runs on
- a SHA-256 checksum so you can check the file

---

## Runway

**Start a company. Run it with bots.**

Pick a business, name your brand, make the calls each week, and watch a little robot team build it in a 3D office. Every week ends with a report that tells you *why* it went the way it did. The office grows as the business does: spare room, studio, open floor, HQ.

<p>
  <img src="apps/runway/office.png" width="400" alt="The office while a week runs">
  <img src="apps/runway/plan.png" width="400" alt="Planning a week">
</p>
<p>
  <img src="apps/runway/report.png" width="400" alt="The weekly report">
  <img src="apps/runway/brand.png" width="400" alt="Naming your brand">
</p>

### What's inside

- **Four businesses.** Clothing brand, product brand, digital agency or app startup. Each has its own economy and its own way to go broke.
- **Your own brand.** Any name (or *Surprise me*), a brand colour and an emblem. They show up on the office wall sign and across the interface.
- **A team of bots.** Over two dozen specialists for data, apps, web, social, SEO, ads, video, design, support, finance, legal, sourcing and more. The hire screen flags the best next hire and says why.
- **Plan every week.** Price and sales, stock, marketing budget by channel, a task for every bot, loans and investors. *Needs attention* lists what's missing with a one-click fix.
- **Or let it run.** *Quick run* plays the suggested week. *Auto* plays 1 to 4 weeks and stops for the big decisions.
- **Reports that explain.** Money in against money out, and a short "why it happened" list, with charts one click away.
- **52 weeks to prove it.** At the end of the year you get a board-meeting score and a grade. Run out of cash two weeks in a row and the company folds.
- **Fully offline.** Single player, no account, no internet needed.

<p><img src="apps/runway/hire.png" width="816" alt="Hiring a bot"></p>

### Controls

| | |
|---|---|
| Orbit the office | Drag empty space |
| Zoom | Pinch, or ⌘-scroll |
| Reset the camera | Double-click empty space |
| Bot card (skills, mood, raise) | Click a bot |
| Plan · Quick run · Auto · Hire | `P` · `R` · `A` · `H` |
| Speed · Skip | `1` `2` `4` `8` · `S` |
| Continue / run · Back | `⏎` · `Esc` |

Your game saves itself every week to `~/Library/Application Support/Runway/`.

---

## How to install

Our apps are not on the Mac App Store and are not notarized by Apple, so macOS asks you to confirm the first time you open one. It takes about a minute, once per app.

### 1. Download

Open the [Releases](../../releases) page and download the `.dmg` file under the app you want (for example **Runway-1.3.dmg**).

### 2. Copy it to Applications

Double-click the `.dmg`. In the window that opens, drag the app icon onto the **Applications** folder. Then eject the disk image (click ⏏ next to it in Finder's sidebar).

### 3. Open it the first time

**macOS 15 Sequoia and macOS 26 Tahoe**

1. Open **Applications** and double-click the app. macOS says it can't check the app for malicious software. Click **Done**.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to *"Runway" was blocked to protect your Mac*, click **Open Anyway**.
4. Confirm with your password or Touch ID, then click **Open Anyway** again.

**macOS 14 Sonoma**

Right-click (or Control-click) the app in Applications, choose **Open**, then click **Open**.

After that the app opens normally, like any other.

### If macOS says the app is "damaged"

That message comes from the download quarantine flag, not from a broken file. Open **Terminal** and run:

```bash
xattr -dr com.apple.quarantine /Applications/Runway.app
```

Then open the app again.

### Updating

Download the newer `.dmg` and drag the app into Applications again. Choose **Replace** when asked. Your saves and settings stay.

### Uninstalling

Drag the app from Applications to the Bin. To remove your saves too, delete its folder in `~/Library/Application Support/` (for Runway, the `Runway` folder).

### Check a download (optional)

Each release lists a SHA-256 checksum. To check that your file matches, open Terminal and run:

```bash
shasum -a 256 ~/Downloads/Runway-1.3.dmg
```

The output should match the checksum on the release page.

## FAQ

**Why do I have to click "Open Anyway"?**
Apple shows that step for every app that isn't notarized through its paid developer programme. It's the same check for any independent Mac app downloaded from the web.

**Is it safe?**
Download our apps only from this page, because copies on other sites could have been changed. If you want to be sure your file is ours, compare its checksum with the one on the release.

**Which Macs does it run on?**
Each release says which macOS version it needs. Runway needs macOS 14 Sonoma or newer and runs natively on both Apple Silicon and Intel Macs.

**Do I need an account or the internet?**
No.

**Where are the Android apps?**
In [kaizen-android-apps](https://github.com/kaizen-digital/kaizen-android-apps).

## About Kaizen

Kaizen Digital Media is a one-founder studio in New Delhi. We design and build websites, Shopify stores and software for brands, and we've shipped for more than fifty of them.

*Kaizen* is Japanese for continuous improvement. We take that literally: small improvements every week, to client work and to our own apps.

**More from Kaizen**

- [Kaizen Android Apps](https://github.com/kaizen-digital/kaizen-android-apps): free apps for Android phones, tablets and TVs.
- [Kaizen Studio](https://kaizendigitalmedia.co.in/studio/): a website builder where every template is made for one kind of business.
- [Mev](https://kaizendigitalmedia.co.in/mev/): an assistant that works across your Mac by voice.

Need a website, store or app for your business? [Get in touch](https://kaizendigitalmedia.co.in/contact/).

## Feedback

- **Bug or idea:** [open an issue](../../issues/new/choose).
- **Security problem:** don't post it publicly. See [SECURITY.md](SECURITY.md).

---

© 2026 Kaizen Digital Media. The apps are free to download, install and use. Please don't re-upload them elsewhere. Link to this page instead, so people always get the real, latest version.
