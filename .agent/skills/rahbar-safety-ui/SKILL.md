---
name: rahbar-safety-ui
description: UI/UX guidelines for the RAHBAR personal safety app. Enforces The Rahbar green/white safety branding, reserving deep red strictly for SOS/active danger, responsive LayoutBuilder clamping (320dp-480dp), bilingual awareness, and honest offline/sync status wording.
---

# RAHBAR Safety UI/UX Guidelines

Use this skill whenever building or modifying Flutter screens, widgets, headers, or status indicators in `lib/presentation/`.

## 1. Visual Identity & Color Discipline
- **Calm Everyday Safety Palette:** Use `AppTheme` (`lib/core/theme/app_theme.dart`) — Pakistan Green (`#047857`, `#059669`, `#064E3B`), light green surface (`#ECFDF5`), clean neutral background (`#F8FAF9`), and crisp white cards.
- **Reserve Deep Emergency Red Strictly for SOS / Danger:** Deep red (`#D32F2F` / `AppTheme.primaryColor` `#E11D48` / `AppTheme.errorColor`) is reserved for the SOS trigger, active emergency banners, critical errors, or urgent danger states. Never decorate routine map buttons, download cards, or normal navigation UI with emergency red.
- **Preserve Silent Danger Stealth:** Never display full-screen red alerts, sirens, or loud modal interruptions when Silent Danger mode triggers.

## 2. Responsive Layout & Overflow Prevention
- Support narrow and standard Android phone widths (`320dp–480dp` and up) without `RenderFlex` overflow.
- Follow the `LayoutBuilder` clamping pattern used in `HomeScreen._buildCoreActions`: constrain dynamic row/card widths with `.clamp(...)` and guard against unbounded or zero constraints.
- Account for `MediaQuery.of(context).padding.bottom + 100.0` on screens inside `AppShell` so content clears `FloatingBottomNavigation`.
- Keep business logic out of widgets: consume Riverpod `StateNotifier` controllers (`lib/application/`) and never place HTTP/SQLite calls directly in `build()`.

## 3. Honest User-Facing Status Labels
Never invent status or imply delivery/protection that does not exist. Use clear, honest labels:
- **Tracking active (online):** `"Tracking active - syncing."`
- **Tracking active (offline):** `"Tracking active - saved on this phone."`
- **Low / weak GPS:** `"Location signal is weak. Last accurate update: [time]."` (never show a stale coordinate as live).
- **Map package missing:** `"Offline navigation is not ready for this area. Download the required map before travelling."`
- **Outside offline coverage:** `"Offline route data does not cover this area. A new route may not be available without internet."`
- **Sync pending vs. confirmed:** `"[N] records waiting to sync."` vs. `"All available records are synced."`
- **Missing permission:** `"Allow location access to start trip tracking."`

## 4. Bilingual Readiness
- Respect `localeProvider` and add new user-facing keys to both `_en` and `_ur` maps in `lib/application/locale_controller.dart` when shipping production UI features.
