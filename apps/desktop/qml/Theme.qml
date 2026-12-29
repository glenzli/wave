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
    readonly property int titleBarHeight: 48
    readonly property int editorStripHeight: 34
    readonly property int transportHeight: 44
    readonly property int workbenchBarHeight: 42
    readonly property int timelineEndPadding: 16
    readonly property int smallControlHeight: 24
    readonly property int compactControlHeight: 28
    readonly property int controlHeight: 32
    readonly property int transportPlaySize: 34
    readonly property int controlIconSize: 17
    readonly property int compactControlRadius: 6
    readonly property int controlRadius: 6
    readonly property int controlHoverMillis: 110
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
    readonly property int fontReading: 13
    readonly property int fontTitle: 14
    readonly property int documentTitleWeight: 670
    readonly property int controlTextRenderType: Qt.platform.os === "osx" ? Text.NativeRendering : Text.QtRendering
    readonly property var assemblyTrackColors: ["#85827a", "#759b71", "#b49360", "#ac7e81", "#8f996d", "#af7d63", "#9f819d", "#a49a70"]

    // Keep parameter controls at a readable width as the timeline expands.
    readonly property int editorRailWidth: 208
    readonly property int editorInspectorWidth: 330
    readonly property int editorParameterMaxWidth: 820
    readonly property int editorControlTrackWidth: 260
    readonly property int editorSectionColumnWidth: 320
    readonly property int editorPanelGap: 10
    readonly property int editorPanelHeaderHeight: 32

    // Base surfaces
    readonly property color window: effectiveDark ? "#191919" : "#f4f4f3"
    readonly property color chrome: effectiveDark ? "#232323" : "#fdfdfc"
    readonly property color panel: effectiveDark ? "#212121" : "#fafaf9"
    readonly property color panelRaised: effectiveDark ? "#272727" : "#ffffff"
    readonly property color panelInset: effectiveDark ? "#1b1b1b" : "#efefee"
    readonly property color surfaceSubtle: effectiveDark ? "#2e2e2e" : "#f1f1f0"
    readonly property color surfaceSelected: selectedControlSurface
    readonly property color parameterPanel: panelRaised
    readonly property color parameterSection: panelRaised
    readonly property color parameterGraph: panelInset
    readonly property color canvasSurround: effectiveDark ? "#191919" : "#ededea"
    readonly property color graphGrid: effectiveDark ? "#303030" : "#e4e4e2"
    readonly property color graphGridStrong: effectiveDark ? "#50504e" : "#ccccc9"
    readonly property color graphFill: effectiveDark ? "#393937" : "#e9e9e7"
    readonly property color waveformSurface: effectiveDark ? "#232323" : "#f8f8f6"
    readonly property color waveformFill: effectiveDark ? "#aeaeab" : "#555553"
    readonly property color waveformPlayed: effectiveDark ? "#eeeeeb" : "#262626"
    readonly property color waveformCenter: effectiveDark ? "#4c4c49" : "#ccccc7"
    readonly property color control: panelRaised
    readonly property color controlQuiet: surfaceSubtle
    readonly property color controlPressed: effectiveDark ? "#3d3d3c" : "#e5e5e3"

    // Buttons and interactions
    readonly property color primaryControl: effectiveDark ? "#e8e8e6" : "#222222"
    readonly property color primaryControlText: effectiveDark ? "#222222" : "#ffffff"
    readonly property color primaryControlHover: effectiveDark ? "#f1f1ef" : "#353535"
    readonly property color primaryControlPressed: effectiveDark ? "#cececb" : "#121212"
    readonly property color buttonSurface: panelRaised
    readonly property color buttonHoverSurface: effectiveDark ? "#303030" : "#f5f5f3"
    readonly property color buttonPressedSurface: controlPressed
    readonly property color buttonGhostHover: surfaceSubtle
    readonly property color buttonGhostPressed: controlPressed
    readonly property color buttonBorder: effectiveDark ? "#4b4b49" : "#d7d7d3"
    readonly property color selectedControlSurface: effectiveDark ? "#3b3b3a" : "#e6e6e3"
    readonly property color selectedControlHover: effectiveDark ? "#464645" : "#dcdcd9"
    readonly property color selectedControlPressed: effectiveDark ? "#525251" : "#cfcfcc"
    readonly property color focusRing: effectiveDark ? "#ababaa" : "#6b6b69"
    readonly property color tooltipSurface: effectiveDark ? "#3b3b3a" : "#2c2c2c"
    readonly property color tooltipText: "#f7f7f5"

    // Structure and borders
    readonly property color border: effectiveDark ? "#393939" : "#e2e2df"
    readonly property color borderStrong: effectiveDark ? "#515151" : "#d1d1ce"
    readonly property color separatorStrong: effectiveDark ? "#4b4b49" : "#c3c3bf"
    readonly property color track: effectiveDark ? "#464645" : "#d1d1ce"

    // Text and icons
    readonly property color textPrimary: effectiveDark ? "#f0f0ef" : "#222222"
    readonly property color textSecondary: effectiveDark ? "#c9c9c7" : "#505050"
    readonly property color controlIconInk: effectiveDark ? "#bfbfbd" : "#555555"
    readonly property color textMuted: effectiveDark ? "#a5a5a3" : "#656563"
    readonly property color textDisabled: effectiveDark ? "#7c7c7a" : "#a4a4a2"
    readonly property color accent: effectiveDark ? "#d4d4d1" : "#434343"
    readonly property color accentText: effectiveDark ? "#1b1b1b" : "#ffffff"
    readonly property color accentSurfaceQuiet: effectiveDark ? "#2d2d2c" : "#f6f6f4"
    readonly property color accentSurface: selectedControlSurface
    readonly property color accentBorder: effectiveDark ? "#848482" : "#81817e"
    readonly property color accentSelectionText: effectiveDark ? "#f0f0ed" : "#2a2a2a"

    // Editing surfaces use quiet depth, not desktop-style full-width boxes.
    readonly property color switchOffSurface: effectiveDark ? "#414140" : "#ddddda"
    readonly property color switchThumb: effectiveDark ? "#ececea" : "#ffffff"
    readonly property color shadowSoft: effectiveDark ? "#44000000" : "#16181818"
    readonly property color shadowStrong: effectiveDark ? "#66000000" : "#24151515"
    readonly property color dialogScrim: effectiveDark ? "#80000000" : "#48000000"
    readonly property color destructiveText: effectiveDark ? "#f2a5a8" : "#a12d37"

    // Semantic chips are evidence signals, not navigation controls. Keep them
    // quieter than the accent and stable between the wall and inspector.
    readonly property color eventSurface: effectiveDark ? "#33332f" : "#efefea"
    readonly property color eventText: effectiveDark ? "#d0d0ca" : "#62625b"
    readonly property color languageSurface: effectiveDark ? "#342f34" : "#f1ecef"
    readonly property color languageText: effectiveDark ? "#decbda" : "#735e6e"

    // Curation colors remain distinct from the interaction colors. They are shared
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
            return effectiveDark ? "#293b2e" : "#e6f0e5";
        case "joy":
            return effectiveDark ? "#40351f" : "#fbf0d7";
        case "sad":
            return effectiveDark ? "#373334" : "#eee9ea";
        case "tense":
            return effectiveDark ? "#462c2f" : "#f8e5e6";
        default:
            return effectiveDark ? "#3b3044" : "#f1e8f6";
        }
    }

    function moodText(value) {
        switch (moodFamily(value)) {
        case "calm":
            return effectiveDark ? "#b2d9ba" : "#3f7350";
        case "joy":
            return effectiveDark ? "#e8cb87" : "#8a6419";
        case "sad":
            return effectiveDark ? "#d2c7ca" : "#6e595f";
        case "tense":
            return effectiveDark ? "#edb7bb" : "#9a4c52";
        default:
            return effectiveDark ? "#dec3dc" : "#765274";
        }
    }

    readonly property color transparent: "#00000000"
}
