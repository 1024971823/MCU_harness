pragma Singleton
import QtQuick
import McuStudio

Item {
    id: root
    visible: false
    width: 0
    height: 0

    // Theme resolution ("system" | "dark" | "light")
    readonly property string mode: Settings.theme ? Settings.theme : "system"
    readonly property bool systemIsDark: Application.styleHints.colorScheme === Qt.Dark
    readonly property bool isDark: mode === "dark" || (mode === "system" && systemIsDark)

    // Rendering capabilities (Software or offscreen renderer falls back to crisp borders without shader layers)
    readonly property bool effectsEnabled: GraphicsInfo.api !== GraphicsInfo.Software && Qt.platform.pluginName !== "offscreen"
    readonly property bool animationsEnabled: !AppInfo.screenshotMode

    function alpha(c, a) {
        return Qt.rgba(c.r, c.g, c.b, a)
    }

    // Surface & background tokens:
    //   Light = Signature Rhine Lab (Warm Lab Alabaster / Dieter Rams / Braun Aerospace)
    //   Dark  = Lone Trail (Trimounts Orbital Deep Space Control Deck)
    readonly property color bgCanvas: isDark ? "#0D1117" : "#F4F3EE"
    readonly property color bgSidebar: isDark ? "#11161F" : "#EAE8E1"
    readonly property color bgSurface: isDark ? "#151C26" : "#FCFCF9"
    readonly property color bgPanel: isDark ? "#131922" : "#F8F7F2"
    readonly property color bgElevated: isDark ? "#1C2432" : "#EFECE4"
    readonly property color bgHover: isDark ? "#222C3D" : "#E5E2D9"
    readonly property color bgActive: isDark ? "#293548" : "#DCD8CC"
    readonly property color codeBg: isDark ? "#0B0F15" : "#EEEDE7"
    readonly property color scrim: isDark ? "#A806090F" : "#6612151C"

    // Crisp structural hairline border tokens
    readonly property color borderSubtle: isDark ? "#1F2937" : "#E2DFD6"
    readonly property color border: isDark ? "#2A3648" : "#D2CEC2"
    readonly property color borderStrong: isDark ? "#3B4B63" : "#B5AFA0"

    // Typography color tokens
    readonly property color textPrimary: isDark ? "#ECF1F6" : "#171B21"
    readonly property color textSecondary: isDark ? "#9BA8B8" : "#4D5562"
    readonly property color textMuted: isDark ? "#66758A" : "#78818F"
    readonly property color textOnAccent: "#FFFFFF"

    // Rhine International Orange & Orbital Teal accents
    readonly property color accent: isDark ? "#FF6624" : "#F2541B"
    readonly property color accentHover: isDark ? "#FF7D45" : "#D94612"
    readonly property color accentPressed: isDark ? "#E55517" : "#BF3B0C"
    readonly property color accentSubtle: alpha(accent, isDark ? 0.16 : 0.11)

    readonly property color brandA: isDark ? "#FF6624" : "#F2541B"
    readonly property color brandB: isDark ? "#F59E0B" : "#EA7C1B"
    readonly property color brandC: isDark ? "#2DD4BF" : "#0D9488"

    // Identity & category hue tokens (harmonized for Rhine Lab palette)
    readonly property color hueViolet: isDark ? "#A78BFA" : "#6D28D9"
    readonly property color hueIndigo: isDark ? "#60A5FA" : "#2563EB"
    readonly property color hueCyan: isDark ? "#2DD4BF" : "#0D9488"
    readonly property color hueSky: isDark ? "#38BDF8" : "#0284C7"
    readonly property color hueEmerald: isDark ? "#34D399" : "#059669"
    readonly property color hueAmber: isDark ? "#FBBF24" : "#D97706"
    readonly property color hueOrange: isDark ? "#FF6624" : "#F2541B"
    readonly property color hueRose: isDark ? "#FB7185" : "#E11D48"
    readonly property color huePink: isDark ? "#F472B6" : "#DB2777"
    readonly property color hueLime: isDark ? "#A3E635" : "#65A30D"
    readonly property color hueSlate: isDark ? "#94A3B8" : "#475569"

    // Rhine Lab technical surface helpers
    readonly property color gridLine: alpha(borderStrong, isDark ? 0.24 : 0.34)
    readonly property color rhineOrange: accent
    readonly property color rhineTeal: hueCyan

    // Semantic status & hardware risk tokens
    readonly property color success: hueEmerald
    readonly property color successSubtle: alpha(hueEmerald, isDark ? 0.13 : 0.10)
    readonly property color warning: hueAmber
    readonly property color warningSubtle: alpha(hueAmber, isDark ? 0.13 : 0.10)
    readonly property color danger: hueRose
    readonly property color dangerSubtle: alpha(hueRose, isDark ? 0.13 : 0.10)
    readonly property color info: hueSky
    readonly property color infoSubtle: alpha(hueSky, isDark ? 0.13 : 0.10)
    readonly property color purple: hueViolet
    readonly property color purpleSubtle: alpha(hueViolet, isDark ? 0.13 : 0.10)

    // Unified diff tokens
    readonly property color diffAddBg: alpha(hueEmerald, isDark ? 0.11 : 0.09)
    readonly property color diffAddText: isDark ? "#6EE7B7" : "#065F46"
    readonly property color diffDelBg: alpha(hueRose, isDark ? 0.11 : 0.09)
    readonly property color diffDelText: isDark ? "#FDA4AF" : "#9F1239"
    readonly property color diffHunkBg: alpha(hueSky, isDark ? 0.11 : 0.09)
    readonly property color diffHunkText: isDark ? "#7DD3FC" : "#075985"

    // 4px spacing grid
    readonly property int s1: 4
    readonly property int s2: 8
    readonly property int s3: 12
    readonly property int s4: 16
    readonly property int s5: 20
    readonly property int s6: 24
    readonly property int s7: 28
    readonly property int s8: 32

    // Crisp technical radii
    readonly property int sm: 3
    readonly property int md: 5
    readonly property int lg: 8
    readonly property int xl: 12
    readonly property int radiusSm: 3
    readonly property int radiusMd: 5
    readonly property int radiusLg: 8
    readonly property int radiusXl: 12
    readonly property int composerRadius: 14
    readonly property int radius2xl: 16
    readonly property int radiusPill: 999

    // Typography
    readonly property string fontSans: "Inter"
    readonly property string fontMono: "JetBrains Mono"

    readonly property int textXs: 11
    readonly property int textSm: 12
    readonly property int textBase: 13
    readonly property int textMd: 14
    readonly property int textLg: 16
    readonly property int textXl: 20
    readonly property int text2xl: 28

    readonly property int chatTextSize: 14
    readonly property real chatLineHeight: 1.6

    readonly property int weightNormal: Font.Normal
    readonly property int weightMedium: Font.Medium
    readonly property int weightSemiBold: Font.DemiBold
    readonly property int weightBold: Font.Bold

    // Motion timings (ms)
    readonly property int animFast: 120
    readonly property int animNormal: 200
    readonly property int animSlow: 340
    readonly property int easingType: Easing.OutCubic

    // Codex Desktop-inspired uncluttered layout dimensions
    readonly property int activityBarWidth: 48
    readonly property int navRailWidth: 60
    readonly property int topBarHeight: 46
    readonly property int statusBarHeight: 26
    readonly property int pluginBarWidth: 48
    readonly property int threadsPanelWidth: 264
    readonly property int pluginPanelDefaultWidth: 468
    readonly property int chatMaxWidth: 820
    readonly property int focusRingWidth: 2
}
