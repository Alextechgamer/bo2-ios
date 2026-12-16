# Build your own app on GitHub, without a Mac

This is the short version. The long one, with every detail and the first successful run, is
[Without a Mac](INSTALL.md#without-a-mac) in the install guide.

You get **your own copy of the app, built from your own game files**. Nobody can hand you a ready-made one: the finished
app contains the game's code, so it stays yours and is never shared.

## Before you start

- A free GitHub account, and the game on Steam.
- Your three **unpacked** game executables, `t6sp.exe.unpacked.exe`, `t6mp.exe.unpacked.exe` and `t6zm.exe.unpacked.exe`
  (about 10 to 13 MB each). They are not the files in your Steam folder; [INSTALL.md, step 3](INSTALL.md#quick-start) says what they are.
  You can build with fewer than three: the app then has only those modes.
- About an hour and a half of GitHub's build time for one build. A free personal account has roughly two such builds a month for private
  repositories; GitHub stops a build that would go over unless you set a spending limit.

## The four steps

**1. Make your own private copy.** On GitHub choose **+**, then **Import repository**. Paste
`https://github.com/Alextechgamer/bo2-ios`, name it, and set it to **Private**.
Do not use **Fork**: a fork of a public repository is always public, and anyone could then download the app a build makes.
The workflow refuses to run in a public repository.

**2. Upload your game files once.** In your private copy open **Releases**, then **Draft a new release**. Type `inputs` as the tag
(exactly that word), drag your three `.unpacked.exe` files into the box, and press **Publish release**. Only you can see it.

**3. Run it.** Open **Actions**, choose **Build IPA**, press **Run workflow**, and press the green button. You do not have to type
anything. A first job checks your files in a few minutes and tells you in plain words if something is wrong (a missing file, a file
still wrapped in Steam's protection, a different game version); only then does the long build start on a GitHub Mac.

**4. Download your app.** When the run turns green, open it and download **BlackOpsII-unsigned** under **Artifacts**. It is kept for one day.
Then delete the `inputs` release and the artifact from your copy.

The file you get is an unsigned IPA. Sign and install it on your phone with SideStore, Sideloadly or a signing service, open the app,
sign in to Steam and choose **Game Files** ([INSTALL.md, from step 8](INSTALL.md#quick-start)). The Steam sign-in and the signing are yours to do.

Not technical? Give ChatGPT or Claude the link to this page: it can walk you through steps 1 to 3.

## If it stops

The run's page shows which step stopped and why, in plain words. The usual ones:

| The message says | What to do |
|---|---|
| This repository is public | You used Fork. Import the repository into a new **private** one (step 1). |
| No `inputs` release / the release is empty | Step 2. The tag must be exactly `inputs`, and the release must be published, not a draft. |
| `t6xx.exe.unpacked.exe` is missing, or only `t6xx.exe` is there | You uploaded the file from your Steam folder. It has to be the unpacked copy. |
| A file has ` (1)` in its name, or is a ZIP | Rename it to exactly `t6mp.exe.unpacked.exe` (and so on), or unzip it, then upload again. |
| Still wrapped in Steam's copy protection | It is the file from Steam, not the unpacked copy. |
| A different version of the game | Update the game in Steam, make the unpacked copies again from that one installation, upload all three. |
| The translate, compile or link step stopped | Download **build-logs** from the run's page and ask for help with it. |

Each run on GitHub starts from scratch, so fix the cause before you run it again.
Want to test the GitHub machine first without any game files? Tick **preflight** when you press Run workflow: it takes a few minutes.

## What is in the app, and what is not

The build contains the game's code translated from **your** executables. Nothing of the game is in this repository. This kit does not include any mod files either.
