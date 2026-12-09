# Hue Button

Turn a Philips Hue Bluetooth bulb on and off with the iPhone **Action button**. No Hue
Bridge needed.

The app talks to the bulb directly over Bluetooth, the same way the Hue app does without a
bridge. It adds **Toggle Light**, **Turn Light On** and **Turn Light Off** actions to iOS.
These actions run in the background from the Action button, Siri, Shortcuts or Control
Center.

## Using it

1. Open Hue Button → **Find Light** → tap your bulb. Allow Bluetooth when asked. If iOS
   asks to pair, tap **Pair**.
2. Use **Toggle** to check that it works.
3. Go to Settings → **Action Button** → swipe to **Shortcut** → *Choose a Shortcut* →
   **Hue Button** → **Toggle Light**.

The bulb has to be within Bluetooth range, about 10 m. If the Hue app is connected to
the bulb at the same moment, the bulb may refuse a second connection. Close the Hue app
fully if that happens.

## How it works

The bulb's light-control service is `932C32BD-0000-47A2-835A-A8D455B859DD`. Its power
characteristic, `…-0002-…`, takes one byte: 1 for on, 0 for off. Hue doesn't document
these; they're the values the community worked out. Each action connects, reads the
power state, writes the new state, and disconnects (`HueButton/HueLight.swift`).

## Builds

Every PR and every merge to `main` is built on GitHub Actions and uploaded to TestFlight,
labeled with the PR. This is the same setup as hello-testflight.

One-time setup:
- Repo secret `ASC_KEY_P8`: the App Store Connect API key file's text.
- The key's Key ID, already in the workflow file. An `ASC_KEY_ID` repo variable overrides it.
- The app record `com.salnav.huebutton` in App Store Connect. The first build registers
  the bundle ID and then tells you to create the app.
