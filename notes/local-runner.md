# Running the Mac checks on our own Mac

The Mac jobs in `ci.yml` and `engine-check.yml` go to a self-hosted runner when
the repository variable `MAC_RUNNER` holds its label. Unset, they use GitHub's `xcode-27` image. That is also the way back: if the Mac
is off, its jobs wait in the queue, so delete the variable and re-run them.

## What stays on GitHub, and why

- **`release.yml`**: it imports the signing certificates and the App Store
  Connect key. GitHub's machine is destroyed afterwards; ours would keep them.
- **`asc-*`, `watch-review`**: they hold the same key.
- **`screenshots.yml`**: it is the job that swamps a small machine. To try it on
  our Mac anyway, set `MAC_SCREENSHOT_RUNNER` to the label and start it by hand.
- **`mac-shots.yml`**: it photographs real windows, which on our Mac needs an
  unlocked screen and a Screen Recording grant. It works where it is.
- **The Linux jobs and Pages**: they take seconds and have not been a problem.

## The repository is public

Anyone can open a pull request, and a pull request can edit the workflow files,
including `runs-on`. The fork condition in the workflows is therefore a default,
not a lock. Two things are the lock, and both come before the runner is registered:

1. Settings > Actions > General > "Approval for running fork pull request
   workflows from contributors" > **Require approval for all external
   contributors**. Before approving a run, read its changes under `.github/`,
   and to everything the jobs execute.
2. The Mac holds nothing worth taking: a standard (not admin) account used only
   for this, with no Apple Account, no signing keys and no personal files.

## The Mac

- Apple silicon. Release macOS and a release Xcode, 27.1 or later (Apple lists
  macOS 26.6 as the minimum for 27.1 to 27.3). `.github/select-xcode.sh` skips
  betas and refuses anything older.
- The MacBook Air this is written for has 8 GB of memory, about what GitHub's
  runner has (7 GB). So: register **one** runner, which takes one job at a time;
  and keep other apps closed. `engine-check.yml` boots a simulator, but passes on 7 GB, and shuts it down when it finishes.
- About 80 GB free for Xcode, the simulator runtime and build products. This is
  an estimate, not something measured here. The Air had 13 GB free of 121 GB on
  30 Dec 2026, so it needs an external SSD or a clear-out first.
- An iOS simulator runtime matching that Xcode, with an iPhone 17 Pro.
- Homebrew and `xcodegen`, installed from the admin account.
- Plugged in, never sleeping, and logged in as the runner's account: the runner's
  macOS service is a LaunchAgent, which runs only while that account is logged in.
  With FileVault on, someone has to log in after every restart.

## The Air as found (30 Dec 2026)

M1, 8 GB, macOS 27.2.1, FileVault off, Command Line Tools but no Xcode, no
`xcodegen`. It is **already the runner for
another project** (GUI-PI-ForFamilies, non-admin account
`agent`, run by a system LaunchDaemon), so do not erase it.

- Give this runner its own account. The jobs run `simctl shutdown all`, and
  `pick-sim.py` takes any simulator already booted; in a shared account both
  would reach into the other project's work.
- A LaunchDaemon runs without a login, which would spare the memory of a second
  desktop session. Whether the simulator works under one is untested; if it does
  not, use the LaunchAgent from the setup below.
- Each runner takes one job at a time, but two runners can still overlap, and 8 GB
  does not have room for that. Settle how they take turns before setting
  `MAC_RUNNER`: for example a lock shared through the runners' job-started and
  job-completed hooks.

## Setup

From the admin account:

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
sudo xcodebuild -runFirstLaunch
brew install xcodegen
sudo pmset -a sleep 0 disablesleep 1
```

Then as the runner's account:

1. `xcodebuild -downloadPlatform iOS`
2. Make sure `which xcodegen` answers. The runner records `PATH` when it is configured.
3. Repository Settings > Actions > Runners > New self-hosted runner > macOS, ARM64.
   Run the commands it shows, adding `--labels cal-mirror-mac` to `./config.sh`.
4. `./svc.sh install && ./svc.sh start`

Last, Settings > Secrets and variables > Actions > Variables: add `MAC_RUNNER`
with the value `cal-mirror-mac`, and run `engine-check` by hand to try it.
