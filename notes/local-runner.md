# Running the Mac checks on our own Mac

The Mac jobs in `ci.yml`, `engine-check.yml` and `screenshots.yml` go to a
self-hosted runner when the repository variable `MAC_RUNNER` holds its label.
Unset, they use GitHub's `xcode-27` image. That is also the way back: if the Mac
is off, its jobs wait in the queue, so delete the variable and re-run them.

## What stays on GitHub, and why

- **`release.yml`**: it imports the signing certificates and the App Store
  Connect key. GitHub's machine is destroyed afterwards; ours would keep them.
- **`asc-*`, `watch-review`**: they hold the same key.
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
- 16 GB of memory. GitHub's runner has 7 GB, and that is where the iOS 27
  simulator chokes, so an 8 GB Mac may stall on `screenshots.yml` too. The
  builds should be fine on 8.
- About 80 GB free for Xcode, the simulator runtime and build products. Like the
  memory figure, this is an estimate, not something measured here.
- An iOS simulator runtime matching that Xcode, with an iPhone 17 Pro.
- Homebrew and `xcodegen`, installed from the admin account.
- Plugged in, never sleeping, and logged in as the runner's account: the runner's
  macOS service is a LaunchAgent, which runs only while that account is logged in.
  With FileVault on, someone has to log in after every restart.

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
