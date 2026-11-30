# Kenjiro iPhone shell

A thin native iPhone wrapper around the Kenjiro web app, built without a Mac.
It hosts the web UI in a WKWebView and adds what a web page can't do: a Bluetooth link to a Garmin
watch (Connect IQ iOS SDK). All app logic lives in the web app and on the watch; Swift is only a pipe.

- `project.yml` — XcodeGen spec; the Xcode project is generated in CI.
- `App/` — Swift shell (`ShellViewController` = web view + bridge, `Garmin` = Connect IQ pipe).
- `App/www/index.html` — start page and the watch-link test.
- `.github/workflows/build.yml` — builds an unsigned `.ipa` on every push and publishes it as release `latest`.

Install: download `Kenjiro.ipa` from the latest release and sideload it with Sideloadly (free Apple ID).

No secrets live in this repository.
