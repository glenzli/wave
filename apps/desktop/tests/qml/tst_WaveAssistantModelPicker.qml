import QtQuick
import QtTest
import EchoDesktop

TestCase {
    id: test
    name: "WaveAssistantModelPicker"
    width: 480
    height: 430
    visible: true
    when: windowShown

    readonly property var codexCatalog: ({ models: [
        { model: "precise", displayName: "Precise", isDefault: true, defaultReasoningEffort: "medium",
            supportedReasoningEfforts: [{ reasoningEffort: "low" }, { reasoningEffort: "medium" }, { reasoningEffort: "high" }] },
        { model: "fast", displayName: "Fast", defaultReasoningEffort: "low",
            supportedReasoningEfforts: [{ reasoningEffort: "low" }] }
    ] })
    readonly property var geminiCatalog: ({ models: [
        { model: "gemini-example", displayName: "Gemini example", defaultReasoningEffort: "high",
            supportedReasoningEfforts: [{ reasoningEffort: "low" }, { reasoningEffort: "high" }] }
    ] })

    QtObject {
        id: api
        property var settings: ({})
        property var models: ({})
        property var modelErrors: ({})
        property var selections: []
        property string loadingModelProvider: ""
        readonly property bool busy: loadingModelProvider !== ""
        signal stateChanged()
        onLoadingModelProviderChanged: stateChanged()

        function selectModel(provider, model, effort) {
            selections = selections.concat([[provider, model, effort]]);
            const updated = Object.assign({}, settings);
            updated.provider = provider;
            updated[provider] = Object.assign({}, settings[provider], { model: model, effort: effort });
            settings = updated;
        }

        function loadModels(provider) {
            loadingModelProvider = provider;
        }
    }

    Item {
        width: 320
        height: 28
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 16

        WaveAssistantModelPicker {
            id: picker
            assistant: api
        }
    }

    function control(name) {
        const item = findChild(picker, name);
        if (item)
            return item;
        const list = findChild(picker, "waveModelList");
        return list ? findChild(list.contentItem, name) : null;
    }

    function init() {
        control("waveModelPopover").close();
        picker.visible = true;
        api.loadingModelProvider = "";
        api.modelErrors = {};
        api.settings = { provider: "codex", codex: { model: "precise", effort: "medium" },
            agy: { model: "gemini-example", effort: "low" } };
        api.models = { codex: codexCatalog, agy: geminiCatalog };
        api.selections = [];
    }

    function openPicker() {
        mouseClick(control("waveModelTrigger"));
        tryCompare(control("waveModelPopover"), "opened", true);
        verify(waitForPolish(test.Window.window));
    }

    function enterModels() {
        openPicker();
        mouseClick(control("waveChooseModel"));
        tryCompare(control("waveModelPopover"), "page", "models");
        verify(waitForPolish(test.Window.window));
    }

    function test_effort_slider_commits_and_reset_uses_provider_default() {
        openPicker();
        const slider = control("waveReasoningSlider");
        verify(slider.visible);
        tryVerify(() => slider.width > 180);
        mouseClick(slider, slider.width - 12, slider.height / 2);
        tryVerify(() => picker.selected.effort === "high");
        compare(api.selections, [["codex", "precise", "high"]]);
        mouseClick(control("waveResetReasoning"));
        compare(api.selections[1], ["codex", "precise", "medium"]);
    }

    function test_saved_effort_is_displayed_when_the_catalog_arrives() {
        api.models = {};
        openPicker();
        compare(api.loadingModelProvider, "codex");
        api.models = { codex: codexCatalog };
        api.loadingModelProvider = "";
        const slider = control("waveReasoningSlider");
        tryCompare(slider, "to", 2);
        compare(slider.value, 1);
        compare(api.selections.length, 0);
    }

    function test_choose_a_provider_row_and_restore_its_saved_effort() {
        enterModels();
        compare(api.selections.length, 0);
        const current = control("waveModel-codex-precise");
        verify(current.highlighted);
        tryVerify(() => control("waveModel-agy-gemini-example").width > 180);
        mouseClick(control("waveModel-agy-gemini-example"));
        compare(api.selections, [["agy", "gemini-example", "low"]]);
        compare(control("waveModelPopover").page, "summary");
        compare(picker.label, "Gemini example");
    }

    function test_loading_the_other_catalog_preserves_active_model() {
        api.models = { codex: codexCatalog };
        enterModels();
        tryVerify(() => control("waveModelList").height > 80);
        mouseClick(control("waveLoadModels-agy"));
        compare(api.loadingModelProvider, "agy");
        compare(api.settings.provider, "codex");
        api.models = { codex: codexCatalog, agy: geminiCatalog };
        api.loadingModelProvider = "";
        tryVerify(() => !!control("waveModel-agy-gemini-example"));
        compare(api.selections.length, 0);
        verify(picker.usable);
    }

    function test_escape_and_hiding_the_sidebar_dismiss_the_popup() {
        enterModels();
        keyClick(Qt.Key_Escape);
        tryCompare(control("waveModelPopover"), "visible", false);
        openPicker();
        compare(control("waveModelPopover").page, "summary");
        picker.visible = false;
        tryCompare(control("waveModelPopover"), "visible", false);
    }
}
