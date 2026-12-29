import QtQuick
import QtQuick.Controls
import QtTest
import EchoDesktop

TestCase {
    id: test
    name: "IndependentEditorHome"
    width: 960; height: 720; visible: true; when: windowShown
    QtObject {
        id: controller
        property var recentProjects: []
        property string opened: ""
        property bool recovered: false
        function openRecentProject(path, recovery) { opened = path; recovered = recovery; return true; }
    }
    IndependentEditorHome { id: home; anchors.fill: parent; controller: controller }
    SignalSpy { id: audio; target: home; signalName: "openAudioRequested" }
    SignalSpy { id: record; target: home; signalName: "recordRequested" }
    SignalSpy { id: project; target: home; signalName: "openProjectRequested" }
    SignalSpy { id: narration; target: home; signalName: "generationRequested" }
    function init() { controller.recentProjects = []; controller.opened = ""; controller.recovered = false; home.generationAvailable = true; audio.clear(); record.clear(); project.clear(); narration.clear(); }
    function entries(count) {
        const result = [];
        for (let i = 0; i < count; ++i) result.push({path: "/fixture/" + i, title: "雨声与旅行 " + i, kind: i % 2 ? "recovery" : "project", sourceCount: 2, folder: "/旅行", modifiedMillis: 1700000000000});
        return result;
    }
    function test_welcome_groups_actions_and_routes_all_four_entries() {
        const a = findChild(home, "editorStart-audio"), r = findChild(home, "editorStart-record");
        const p = findChild(home, "editorStart-project"), n = findChild(home, "editorStart-generation");
        const recent = findChild(home, "editorRecentCard");
        tryVerify(function() { return a.width > 100 && a.height === 64; });
        compare(a.width, p.width);
        compare(r.y, n.y);
        compare(r.height, n.height);
        verify(a.mapToItem(home, 0, a.height).y < p.mapToItem(home, 0, 0).y);
        verify(p.mapToItem(home, 0, p.height).y < r.mapToItem(home, 0, 0).y);
        verify(p.mapToItem(home, p.width, 0).x < recent.mapToItem(home, 0, 0).x);
        mouseClick(a); compare(audio.count, 1);
        mouseClick(r); compare(record.count, 1);
        mouseClick(p); compare(project.count, 1);
        home.generationAvailable = false; mouseClick(n); compare(narration.count, 0);
        home.generationAvailable = true; mouseClick(n); compare(narration.count, 1);
        compare(narration.signalArguments[0][0], n);
    }
    function test_large_recent_list_stays_bounded_and_last_item_is_reachable() {
        controller.recentProjects = entries(1000);
        const list = findChild(home, "editorRecentProjects");
        tryVerify(function() { return list.height > 100 && list.height < 400; });
        compare(list.count, 1000); verify(list.contentItem.children.length < 30);
        list.positionViewAtIndex(999, ListView.End);
        tryVerify(function() { return !!list.itemAtIndex(999); });
        mouseClick(list.itemAtIndex(999)); compare(controller.opened, "/fixture/999"); verify(controller.recovered);
    }
    function test_saved_project_opens_directly_without_recovery_popup() {
        controller.recentProjects = entries(2);
        const list = findChild(home, "editorRecentProjects");
        list.positionViewAtBeginning();
        tryVerify(function() { return !!list.itemAtIndex(0); });
        mouseClick(list.itemAtIndex(0)); compare(controller.opened, "/fixture/0"); verify(!controller.recovered);
    }
}
