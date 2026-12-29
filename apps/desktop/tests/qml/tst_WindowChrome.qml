import QtQuick
import QtQuick.Window
import QtTest
import EchoDesktop

TestCase {
    id: testCase
    name: "WindowChrome"
    visible: true
    width: 1500; height: 180
    when: windowShown
    QtObject {
        id: host
        property int visibility: Window.Windowed
        property int moves: 0
        function startSystemMove() { ++moves; }
    }
    MainTitleBar {
        id: library
        width: testCase.width; height: implicitHeight
        hostWindow: host; editor: ({dirty:false,canUndo:false,canRedo:false}); assembly: ({dirty:false,canUndo:false,canRedo:false})
        workspaceIndex: 0; editorAvailable: false; jobsActive: false; activeJobCount: 0
    }
    IndependentTitleBar {
        id: independent
        y: 80
        width: testCase.width; height: implicitHeight
        hostWindow: host; projectName: "A long field recording project with music and narration.echo"
        dirty: true; processing: false; hasSource: true; hasProject: true; multitrack: false
    }
    SignalSpy { id: openAction; target: independent; signalName: "openProjectRequested" }
    SignalSpy { id: closeAction; target: independent; signalName: "closeProjectRequested" }
    SignalSpy { id: modeAction; target: independent; signalName: "multitrackRequested" }
    SignalSpy { id: undoAction; target: independent; signalName: "undoRequested" }
    SignalSpy { id: redoAction; target: independent; signalName: "redoRequested" }

    function centerY(item, target) { return item.mapToItem(target, item.width/2, item.height/2).y; }
    function test_brand_and_action_share_vertical_center() {
        const brand=findChild(library,"brandLabel"), button=findChild(library,"independentEditorButton");
        compare(library.height, Theme.titleBarHeight);
        compare(independent.height, Theme.titleBarHeight);
        const center = Theme.titleBarHeight / 2;
        verify(Math.abs(centerY(brand, library) - center) < 0.6);
        compare(centerY(button, library), center);
        for (const name of ["waveformModeButton", "multitrackModeButton", "openProjectButton", "saveProjectButton", "closeProjectButton", "waveAssistantButton"])
            compare(centerY(findChild(independent, name), independent), center);
    }
    function test_document_header_stays_centered_and_separate_data() {
        return [{tag:"minimum",w:1240},{tag:"minimum-multitrack",w:1240,multitrack:true},
                {tag:"wide",w:1800},{tag:"fullscreen",w:1500,full:true}];
    }
    function test_document_header_stays_centered_and_separate(data) {
        testCase.width=data.w;host.visibility=data.full ? Window.FullScreen : Window.Windowed;
        independent.multitrack=!!data.multitrack;
        verify(waitForPolish(independent.Window.window));
        verify(waitForRendering(independent));
        const modes=findChild(independent,"editorModes");
        const identity=findChild(independent,"projectIdentity"), actions=findChild(independent,"projectActions");
        const left=modes.mapToItem(independent,0,0).x;
        verify(Math.abs(left+modes.width/2-independent.width/2)<0.6);
        verify(identity.mapToItem(independent,identity.width,0).x+12<=left);
        verify(left+modes.width+12<=actions.mapToItem(independent,0,0).x);
        if (Qt.platform.os==="osx") compare(independent.leftPadding,data.full ? 16 : 88);
        independent.multitrack=false;
    }
    function test_unsaved_marker_stays_next_to_the_project_name() {
        const projectTitle = findChild(independent, "projectTitle");
        const marker = findChild(independent, "projectDirtyMarker");
        const previousName = independent.projectName;
        independent.projectName = "Field recording";
        tryVerify(() => {
            const titleEnd = projectTitle.mapToItem(independent, projectTitle.width, 0).x;
            return Math.abs(marker.mapToItem(independent, 0, 0).x - titleEnd - 8) < 0.6;
        });
        independent.projectName = previousName;
    }
    function test_filename_yields_space_to_the_project_title() {
        const originalWidth = testCase.width;
        const originalName = independent.projectName;
        const originalFile = independent.projectFileName;
        testCase.width = 1240;
        independent.projectName = "Rain on the Stairwell";
        const title = findChild(independent, "projectTitle");
        const filename = findChild(independent, "projectFileLabel");
        independent.projectFileName = "Take.wave";
        tryCompare(filename, "visible", true);
        tryVerify(() => title.width >= Math.floor(title.implicitWidth));
        independent.projectFileName = "A very long recording and delivery revision name for the portable Wave project.wave";
        tryCompare(filename, "visible", false);
        tryVerify(() => title.width >= Math.floor(title.implicitWidth));
        testCase.width = originalWidth;
        independent.projectName = originalName;
        independent.projectFileName = originalFile;
    }
    function test_welcome_keeps_open_and_settings_in_the_titlebar() {
        independent.welcomePage = true;
        verify(findChild(independent, "openProjectButton").visible);
        verify(findChild(independent, "waveSettingsButton").visible);
        for (const name of ["projectIdentity", "editorModes", "undoProjectButton", "redoProjectButton",
                             "saveProjectButton", "exportAudioButton", "waveAssistantButton"])
            verify(!findChild(independent, name).visible);
        independent.welcomePage = false;
        verify(findChild(independent, "editorModes").visible);
        verify(findChild(independent, "waveAssistantButton").visible);
    }
    function test_buttons_route_actions_without_starting_window_drag() {
        openAction.clear();modeAction.clear();host.moves=0;
        mouseClick(findChild(independent,"openProjectButton"));
        compare(openAction.count,1);compare(host.moves,0);
        mouseClick(findChild(independent,"multitrackModeButton"));
        compare(modeAction.count,1);compare(host.moves,0);
        independent.processing=true;
        mouseClick(findChild(independent,"openProjectButton"));
        compare(openAction.count,1);
        independent.processing=false;
    }
    function test_project_close_action_requires_a_project_and_idleness() {
        const button = findChild(independent, "closeProjectButton");
        compare(button.text, "");
        compare(button.toolTipText, "Close project");
        verify(button.source.toString().endsWith("/circle-x.svg"));
        compare(button.icon.color, Theme.destructiveText);
        closeAction.clear();
        host.moves = 0;
        const save = findChild(independent, "saveProjectButton");
        verify(save.source.toString().endsWith("/save.svg"));
        mouseClick(button);
        compare(closeAction.count, 1);
        compare(host.moves, 0);
        independent.processing = true;
        compare(button.icon.color, Theme.textDisabled);
        mouseClick(button);
        compare(closeAction.count, 1);
        independent.processing = false;
        independent.hasProject = false;
        verify(!button.visible);
        independent.hasProject = true;
    }
    function test_hover_tooltip_uses_the_workbench_style() {
        const button = findChild(independent, "openProjectButton");
        const hint = findChild(button, "echoToolTip");
        mouseMove(testCase, 10, 150);
        tryCompare(hint, "active", false);
        mouseMove(button, button.width / 2, button.height / 2);
        tryCompare(button, "hovered", true);
        tryCompare(hint, "active", true);
        verify(hint.item);
        tryCompare(hint.item, "opened", true);
        compare(hint.item.text, button.toolTipText);
        compare(hint.item.background.color, Theme.tooltipSurface);
        verify(hint.item.background.radius > 0);
        verify(hint.item.y >= button.height);
        mouseMove(testCase, 10, 150);
        tryCompare(hint, "active", false);
        verify(!hint.item);
    }
    function test_history_icons_preserve_availability_and_route_without_drag() {
        undoAction.clear();redoAction.clear();host.moves=0;
        independent.canUndo=true;independent.canRedo=false;
        mouseClick(findChild(independent,"undoProjectButton"));
        mouseClick(findChild(independent,"redoProjectButton"));
        compare(undoAction.count,1);compare(redoAction.count,0);
        independent.canRedo=true;
        mouseClick(findChild(independent,"redoProjectButton"));
        compare(redoAction.count,1);compare(host.moves,0);
        independent.processing=true;
        mouseClick(findChild(independent,"undoProjectButton"));
        compare(undoAction.count,1);
        independent.processing=false;independent.canUndo=false;independent.canRedo=false;
    }
    function test_disabled_history_icons_are_visible_data() {
        return [
            {tag: "light", mode: Theme.AppearanceMode.Light},
            {tag: "dark", mode: Theme.AppearanceMode.Dark}
        ];
    }
    function test_disabled_history_icons_are_visible(data) {
        const previousMode = Theme.mode;
        Theme.mode = data.mode;
        try {
            verify(waitForRendering(independent));
            const image = grabImage(independent);
            const scale = image.width / independent.width;
            for (const name of ["undoProjectButton", "redoProjectButton"]) {
                const button = findChild(independent, name);
                verify(!button.enabled);
                const center = button.mapToItem(independent, button.width / 2, button.height / 2);
                let matchingPixels = 0;
                for (let y = -8; y <= 8; ++y) {
                    for (let x = -8; x <= 8; ++x) {
                        const pixel = image.pixel(Math.round((center.x + x) * scale),
                                                  Math.round((center.y + y) * scale));
                        const ink = Theme.textDisabled;
                        if (Math.abs(pixel.r - ink.r) < 0.12 && Math.abs(pixel.g - ink.g) < 0.12
                            && Math.abs(pixel.b - ink.b) < 0.12)
                            ++matchingPixels;
                    }
                }
                verify(matchingPixels > 3, name + " has no disabled-state glyph");
            }
        } finally {
            Theme.mode = previousMode;
        }
    }
    function test_blank_chrome_moves_the_window() {
        host.moves=0;
        const modes = findChild(independent, "editorModes");
        const actions = findChild(independent, "projectActions");
        const modeEnd = modes.mapToItem(independent, modes.width, 0).x;
        const actionsStart = actions.mapToItem(independent, 0, 0).x;
        const start = Math.round((modeEnd + actionsStart) / 2);
        const y = Math.round(independent.height / 2);
        mousePress(independent, start, y, Qt.LeftButton);
        mouseMove(independent, start + 24, y, 50, Qt.LeftButton);
        mouseRelease(independent, start + 24, y, Qt.LeftButton);
        tryCompare(host,"moves",1);
    }
}
