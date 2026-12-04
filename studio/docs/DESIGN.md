---
version: alpha
name: Quiet Precision
description: Ultra-minimalist desktop workbench design system for MCU Harness Studio combining Gallery Precision Light and Obsidian Instrument Dark with progressive disclosure and zero decorative clutter.
---

# MCU Harness Studio — "Quiet Precision" Design Specification

Inspired by architectural Swiss functionalism, single-focus developer consoles, and high-contrast precision instrumentation:
- **Zero competing chrome**: Single unified `TopBar` (48px), whisper-quiet collapsible left workspace sidebar (248px), slide-over right hardware drawer, and plain-text 24px `StatusBar`.
- **Progressive disclosure**: Secondary workflows (Skills, Plugins, Archive, Settings, Hardware Inspector) stay out of the main canvas until requested.
- **No decorative clutter**: Zero `ALL CAPS` eyebrow kickers above headings, zero multi-hue rainbow pill walls, zero nested card-in-card cages, and immediate opening directly into the live workspace.

## Color Tokens

Single deliberate Signal Vermilion primary accent over high-contrast architectural neutrals; semantic hues reserved strictly for live hardware and RTOS status.

```yaml
colors:
  light:
    canvas: "#FFFFFF"
    sidebar: "#F6F6F5"
    surface: "#FFFFFF"
    panel: "#FAFAFA"
    elevated: "#F2F2F0"
    hover: "#ECECE9"
    active: "#E5E5E1"
    borderSubtle: "#ECECE9"
    border: "#E4E4E1"
    borderStrong: "#C9C9C4"
    textPrimary: "#141413"
    textSecondary: "#575753"
    textMuted: "#8A8A84"
    accent: "#D9480F"
  dark:
    canvas: "#0E0F11"
    sidebar: "#131417"
    surface: "#16171B"
    panel: "#141519"
    elevated: "#1D1F25"
    hover: "#24262E"
    active: "#2D303A"
    borderSubtle: "#21232B"
    border: "#282B33"
    borderStrong: "#3B3F4B"
    textPrimary: "#F2F2F3"
    textSecondary: "#A1A4AE"
    textMuted: "#727684"
    accent: "#F05D23"
```

## Typography

Two typefaces (`Inter` UI + `JetBrains Mono` register/symbol telemetry) using sentence case across all UI labels and strict hierarchical contrast via weight and ink color.

```yaml
typography:
  sans: "Inter"
  mono: "JetBrains Mono"
  display:
    fontSize: 26px
    fontWeight: 600
  heading:
    fontSize: 18px
    fontWeight: 600
  body:
    fontSize: 14px
    fontWeight: 400
    lineHeight: 1.6
  meta:
    fontSize: 12px
    fontWeight: 500
```

## Layout Dimensions & Radii

```yaml
spacing:
  unit: 4px
  sidebarWidth: 248px
  topBarHeight: 48px
  statusBarHeight: 24px
  chatMaxWidth: 760px
rounded:
  sm: 4px
  md: 6px
  lg: 10px
  xl: 14px
  full: 999px
motion:
  fast: 120ms
  normal: 180ms
  slow: 280ms
  easing: OutCubic
```
