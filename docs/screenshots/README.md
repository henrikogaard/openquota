# README screenshots

- `popover-light.png`: English, light appearance (2× Retina).
- `popover-dark-nb.png`: Norwegian Bokmål, dark appearance (2× Retina).

Rendered from the native macOS 26 SwiftUI views using synthetic `--demo` data
after the Tidegauge-aligned UI refresh (semantic health rings, burn-rate pacing,
capsule period controls, and tactile footer bar). All readings are synthetic; no
real accounts or credentials appear.

To refresh them, bundle the app using `bash scripts/bundle.sh`, quit any older
instance, then launch `dist/OpenQuota.app` with `--demo`. Use English/light and
Norwegian/dark appearance, open the popover at its top scroll position, and
capture the native window. Preserve the Demo Data footer, inspect the rendered
images, and keep both screenshots at the same scale.
