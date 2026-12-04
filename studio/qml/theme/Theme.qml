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

    // Rendering capabilities
    readonly property bool effectsEnabled: GraphicsInfo.api !== GraphicsInfo.Software && Qt.platform.pluginName !== "offscreen"
    readonly property bool animationsEnabled: !AppInfo.screenshotMode

    function alpha(c, a) {
        return Qt.rgba(c.r, c.g, c.b, a)
    }

    // "Quiet Precision" architectural neutral palette
    readonly property color bgCanvas: isDark ? "#0E0F11" : "#FFFFFF"
    readonly property color bgSidebar: isDark ? "#131417" : "#F6F6F5"
    readonly property color bgSurface: isDark ? "#16171B" : "#FFFFFF"
    readonly property color bgPanel: isDark ? "#141519" : "#FAFAFA"
    readonly property color bgElevated: isDark ? "#1D1F25" : "#F2F2F0"
    readonly property color bgHover: isDark ? "#24262E" : "#ECECE9"
    readonly property color bgActive: isDark ? "#2D303A" : "#E5E5E1"
    readonly property color codeBg: isDark ? "#111216" : "#F5F5F4"
    readonly property color scrim: isDark ? "#A8050608" : "#52141413"

    // Clean 1px hairline border tokens
    readonly property color borderSubtle: isDark ? "#21232B" : "#ECECE9"
    readonly property color border: isDark ? "#282B33" : "#E4E4E1"
    readonly property color borderStrong: isDark ? "#3B3F4B" : "#C9C9C4"

    // Typography color tokens (WCAG AA contrast)
    readonly property color textPrimary: isDark ? "#F2F2F3" : "#141413"
    readonly property color textSecondary: isDark ? "#A1A4AE" : "#575753"
    readonly property color textMuted: isDark ? "#727684" : "#8A8A84"
    readonly property color textOnAccent: "#FFFFFF"

    // Single deliberate Signal Vermilion accent
    readonly property color accent: isDark ? "#F05D23" : "#D9480F"
    readonly property color accentHover: isDark ? "#F47442" : "#C03D0A"
    readonly property color accentPressed: isDark ? "#D94B14" : "#A63308"
    readonly property color accentSubtle: alpha(accent, isDark ? 0.14 : 0.09)

    readonly property color brandA: accent
    readonly property color brandB: accent
    readonly property color brandC: isDark ? "#2DD4BF" : "#0D9488"

    // Semantic status & category hue tokens (strictly functional)
    readonly property color hueViolet: isDark ? "#A78BFA" : "#6D28D9"
    readonly property color hueIndigo: isDark ? "#818CF8" : "#3B5BDB"
    readonly property color hueCyan: isDark ? "#2DD4BF" : "#0D9488"
    readonly property color hueSky: isDark ? "#38BDF8" : "#0284C7"
    readonly property color hueEmerald: isDark ? "#34D399" : "#099268"
    readonly property color hueAmber: isDark ? "#FBBF24" : "#D97706"
    readonly property color hueOrange: accent
    readonly property color hueRose: isDark ? "#FB7185" : "#E03131"
    readonly property color huePink: isDark ? "#F472B6" : "#DB2777"
    readonly property color hueLime: isDark ? "#A3E635" : "#65A30D"
    readonly property color hueSlate: isDark ? "#94A3B8" : "#575753"

    // Compatibility tokens
    readonly property color gridLine: alpha(border, 0.5)
    readonly property color rhineOrange: accent
    readonly property color rhineTeal: hueCyan

    // Semantic hardware & safety tokens
    readonly property color success: hueEmerald
    readonly property color successSubtle: alpha(hueEmerald, isDark ? 0.12 : 0.09)
    readonly property color warning: hueAmber
    readonly property color warningSubtle: alpha(hueAmber, isDark ? 0.12 : 0.09)
    readonly property color danger: hueRose
    readonly property color dangerSubtle: alpha(hueRose, isDark ? 0.12 : 0.09)
    readonly property color info: hueSky
    readonly property color infoSubtle: alpha(hueSky, isDark ? 0.12 : 0.09)
    readonly property color purple: hueViolet
    readonly property color purpleSubtle: alpha(hueViolet, isDark ? 0.12 : 0.09)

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

    // Clean, cohesive radii
    readonly property int sm: 4
    readonly property int md: 6
    readonly property int lg: 10
    readonly property int xl: 14
    readonly property int radiusSm: 4
    readonly property int radiusMd: 6
    readonly property int radiusLg: 10
    readonly property int radiusXl: 14
    readonly property int composerRadius: 14
    readonly property int radius2xl: 16
    readonly property int radiusPill: 999

    // Typography scale (2 font families, disciplined body steps)
    readonly property string fontSans: "Inter"
    readonly property string fontMono: "JetBrains Mono"

    readonly property int textXs: 11
    readonly property int textSm: 12
    readonly property int textBase: 13
    readonly property int textMd: 14
    readonly property int textLg: 16
    readonly property int textXl: 18
    readonly property int text2xl: 26

    readonly property int chatTextSize: 14
    readonly property real chatLineHeight: 1.6

    readonly property int weightNormal: Font.Normal
    readonly property int weightMedium: Font.Medium
    readonly property int weightSemiBold: Font.DemiBold
    readonly property int weightBold: Font.Bold

    // Motion timings (ms)
    readonly property int animFast: 120
    readonly property int animNormal: 180
    readonly property int animSlow: 280
    readonly property int easingType: Easing.OutCubic

    // Minimal uncluttered layout dimensions
    readonly property int activityBarWidth: 48
    readonly property int navRailWidth: 60
    readonly property int topBarHeight: 48
    readonly property int statusBarHeight: 24
    readonly property int pluginBarWidth: 48
    readonly property int threadsPanelWidth: 248
    readonly property int pluginPanelDefaultWidth: 440
    readonly property int chatMaxWidth: 760
    readonly property int focusRingWidth: 2
}
