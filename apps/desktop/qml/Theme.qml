pragma Singleton

//! Echo theme tokens, mirroring Shadow's Theme contract. `mode` selects
//! System / Light / Dark and is bound by the shell from UiPreferences;
//! `effectiveDark` resolves the actual palette.

import QtQuick

QtObject {
    enum AppearanceMode {
        System,
        Light,
        Dark
    }

    property int mode: Theme.AppearanceMode.System
    readonly property bool effectiveDark: {
        if (mode === Theme.AppearanceMode.Dark) {
            return true;
        }
        if (mode === Theme.AppearanceMode.Light) {
            return false;
        }
        return typeof uiPrefs !== "undefined" ? uiPrefs.dark : true;
    }

    // Density tokens
    readonly property int titleBarHeight: 40
    readonly property int editorStripHeight: 34
    readonly property int transportHeight: 38
    readonly property int workbenchBarHeight: 38
    readonly property int timelineEndPadding: 16
    readonly property int compactControlHeight: 28
    readonly property int controlHeight: 32
    readonly property int compactControlRadius: 5
    readonly property int controlRadius: 6
    readonly property int panelRadius: 7
    readonly property int dialogRadius: 10
    readonly property int cardRadius: 13
    readonly property int spaceXs: 4
    readonly property int spaceSm: 8
    readonly property int spaceMd: 12
    readonly property int spaceLg: 16
    readonly property int sectionSpacing: 14
    readonly property int panelPadding: 16
    readonly property int fontBody: 12
    readonly property int fontMeta: 10
    readonly property int fontSection: 11
    readonly property var assemblyTrackColors: ["#498eba", "#759b71", "#b49360", "#ad799e", "#6c9ea0", "#af7d63", "#8286ba", "#979561"]

    // Keep parameter controls at a readable width as the timeline expands.
    readonly property int editorRailWidth: 208
    readonly property int editorInspectorWidth: 330
    readonly property int editorParameterMaxWidth: 820
    readonly property int editorControlTrackWidth: 260
    readonly property int editorSectionColumnWidth: 320
    readonly property int editorPanelGap: 10
    readonly property int editorPanelHeaderHeight: 32

    // Base surfaces
    readonly property color window: effectiveDark ? "#18191b" : "#f3f3f1"
    readonly property color chrome: effectiveDark ? "#222325" : "#fdfdfc"
    readonly property color panel: effectiveDark ? "#202123" : "#fafaf9"
    readonly property color panelRaised: effectiveDark ? "#262729" : "#ffffff"
    readonly property color panelInset: effectiveDark ? "#1b1c1e" : "#f0f0ee"
    readonly property color surfaceSubtle: effectiveDark ? "#2c2d30" : "#f2f2f0"
    readonly property color surfaceSelected: effectiveDark ? "#2b3641" : "#e8eff6"
    readonly property color parameterPanel: panelRaised
    readonly property color parameterSection: panelRaised
    readonly property color parameterGraph: panelInset
    readonly property color canvasSurround: effectiveDark ? "#181b21" : "#edf0f4"
    readonly property color graphGrid: effectiveDark ? "#2b3036" : "#e1e4e7"
    readonly property color graphGridStrong: effectiveDark ? "#424951" : "#cbd1d6"
    readonly property color graphFill: effectiveDark ? "#22374c" : "#dfeaf5"
    readonly property color waveformSurface: effectiveDark ? "#1e2631" : "#f8fafc"
    readonly property color waveformFill: effectiveDark ? "#9cb9d9" : "#3b618b"
    readonly property color waveformPlayed: effectiveDark ? "#72cbd3" : "#176877"
    readonly property color waveformCenter: effectiveDark ? "#354959" : "#ccdbe5"
    readonly property color control: panelRaised
    readonly property color controlQuiet: surfaceSubtle
    readonly property color controlPressed: effectiveDark ? "#333538" : "#e9e9e6"

    // Buttons and interactions
    readonly property color buttonSurface: panelRaised
    readonly property color buttonHoverSurface: effectiveDark ? "#303236" : "#f5f5f3"
    readonly property color buttonPressedSurface: controlPressed
    readonly property color buttonGhostHover: surfaceSubtle
    readonly property color buttonGhostPressed: controlPressed
    readonly property color buttonBorder: effectiveDark ? "#494b50" : "#d6d7d4"
    readonly property color focusRing: effectiveDark ? "#76a6d4" : "#5a91cb"
    readonly property color tooltipSurface: effectiveDark ? "#383b40" : "#292d33"
    readonly property color tooltipText: "#f6f7f8"

    // Structure and borders
    readonly property color border: effectiveDark ? "#36373a" : "#dedfdb"
    readonly property color borderStrong: effectiveDark ? "#4d5055" : "#ccceca"
    readonly property color separatorStrong: effectiveDark ? "#484b50" : "#bfc2c2"
    readonly property color track: effectiveDark ? "#42464b" : "#cdd0ce"

    // Text and icons
    readonly property color textPrimary: effectiveDark ? "#f0f0ef" : "#222427"
    readonly property color textSecondary: effectiveDark ? "#c8c9cb" : "#4b5056"
    readonly property color textMuted: effectiveDark ? "#a1a5ac" : "#62686e"
    readonly property color textDisabled: effectiveDark ? "#787c83" : "#a0a4aa"
    readonly property color accent: effectiveDark ? "#7baadb" : "#286ca9"
    readonly property color accentText: effectiveDark ? "#0d1117" : "#ffffff"
    readonly property color accentSurfaceQuiet: effectiveDark ? "#1b2a39" : "#f4f8fc"
    readonly property color accentSurface: effectiveDark ? "#223d58" : "#eaf2fa"
    readonly property color accentBorder: effectiveDark ? "#5e95c4" : "#91b4d8"
    readonly property color accentSelectionText: effectiveDark ? "#b9d6ee" : "#285f9c"

    // Editing surfaces use quiet depth, not desktop-style full-width boxes.
    readonly property color switchOffSurface: effectiveDark ? "#2e343b" : "#dfe4e8"
    readonly property color switchThumb: effectiveDark ? "#f2f7f8" : "#ffffff"
    readonly property color shadowSoft: effectiveDark ? "#44000000" : "#1618202a"
    readonly property color shadowStrong: effectiveDark ? "#66000000" : "#24151b24"
    readonly property color dialogScrim: effectiveDark ? "#80000000" : "#48000000"
    readonly property color destructiveText: effectiveDark ? "#f2a5a8" : "#a12d37"

    // Semantic chips are evidence signals, not navigation controls. Keep them
    // quieter than the accent and stable between the wall and inspector.
    readonly property color eventSurface: effectiveDark ? "#29343a" : "#e9eff1"
    readonly property color eventText: effectiveDark ? "#c1d0d5" : "#52676f"
    readonly property color languageSurface: effectiveDark ? "#302f3f" : "#efedf5"
    readonly property color languageText: effectiveDark ? "#cec9e1" : "#655d7a"

    // Curation colors remain distinct from navigation blue. They are shared
    // by cards, the inspector and floating/bottom toolbars.
    readonly property color likeAccent: effectiveDark ? "#e58a91" : "#cd5b65"
    readonly property color likeSurface: effectiveDark ? "#3e292f" : "#f9e7e9"
    readonly property color ratingAccent: effectiveDark ? "#e3bd68" : "#b78120"
    readonly property color ratingSurface: effectiveDark ? "#3a3222" : "#fbf2df"

    // Status colors shared with Shadow.
    readonly property color warningSurface: effectiveDark ? "#3b3324" : "#f8ecd2"
    readonly property color warningText: effectiveDark ? "#a99268" : "#76520d"

    function moodFamily(value) {
        const mood = String(value || "").toLocaleLowerCase();
        if (mood.includes("calm") || mood.includes("quiet") || mood.includes("peace") || mood.includes("平静") || mood.includes("安静") || mood.includes("放松"))
            return "calm";
        if (mood.includes("happy") || mood.includes("joy") || mood.includes("快乐") || mood.includes("愉快") || mood.includes("开心"))
            return "joy";
        if (mood.includes("sad") || mood.includes("melanch") || mood.includes("悲伤") || mood.includes("忧郁"))
            return "sad";
        if (mood.includes("tense") || mood.includes("angry") || mood.includes("fear") || mood.includes("紧张") || mood.includes("愤怒") || mood.includes("害怕"))
            return "tense";
        return "neutral";
    }

    function moodSurface(value) {
        switch (moodFamily(value)) {
        case "calm":
            return effectiveDark ? "#213b39" : "#e3f2ef";
        case "joy":
            return effectiveDark ? "#40351f" : "#fbf0d7";
        case "sad":
            return effectiveDark ? "#263648" : "#e7eef8";
        case "tense":
            return effectiveDark ? "#462c2f" : "#f8e5e6";
        default:
            return effectiveDark ? "#3b3044" : "#f1e8f6";
        }
    }

    function moodText(value) {
        switch (moodFamily(value)) {
        case "calm":
            return effectiveDark ? "#a9d9d2" : "#31786f";
        case "joy":
            return effectiveDark ? "#e8cb87" : "#8a6419";
        case "sad":
            return effectiveDark ? "#b9cee8" : "#486d9c";
        case "tense":
            return effectiveDark ? "#edb7bb" : "#9a4c52";
        default:
            return effectiveDark ? "#d8c0e7" : "#75508c";
        }
    }

    readonly property color transparent: "#00000000"
}
