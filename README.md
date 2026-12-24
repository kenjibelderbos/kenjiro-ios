# Kenjiro for iPhone

The native iPhone app of a personal training site: SwiftUI, built without a Mac. It reads everything from the site's JSON API and
keeps it on the phone, so every screen also opens without a connection. During a workout it talks to a Garmin watch over Bluetooth.

- `project.yml`: XcodeGen spec; the Xcode project is generated in CI.
- `App/Cloud.swift`: the API with the copy on the phone. `App/Models.swift`: its answers.
- `App/WeekViews.swift`, `ActivityView.swift`, `CreatineView.swift`: Week tab. `Gym*.swift`: Gym tab. `HeatmapTab.swift`: Map tab.
  `Planner*.swift`: Routes tab.
- `App/MapCanvas.swift`, `Heat.swift`: Apple's map with a density heatmap on it. `App/Charts.swift`: charts and elevation profile.
- `App/Garmin.swift`, `WatchLink.swift`, `WatchView.swift`: the watch (Connect IQ iOS SDK).
- `App/Demo.swift`: invented data for the screenshots CI makes in the simulator (`-demo`, `-tab map`, `-open creatine`).
- `.github/workflows/build.yml`: compiles every push; `main` also goes to TestFlight.

No secrets live in this repository.
