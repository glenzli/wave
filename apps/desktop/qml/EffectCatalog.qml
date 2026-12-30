//! Search and selection for any effect chain. The caller supplies the available processing.
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: catalog

    property var effectModel: []
    property int modelRevision: 0
    property string targetTitle: ""
    property string unavailableLabel: qsTr("Unavailable")
    property string selectedCategoryId: "all"
    property alias searchText: searchField.text

    signal effectAddRequested(string effectId)

    readonly property int modelCount: !effectModel ? 0 : (effectModel.count ?? effectModel.length ?? 0)
    readonly property var entries: projectEntries(effectModel, modelCount, modelRevision)
    readonly property var categories: indexCategories(entries)
    readonly property var matches: filterEntries(entries, selectedCategoryId, searchText)

    implicitWidth: 380
    implicitHeight: 460
    radius: Theme.dialogRadius
    color: Theme.panelRaised
    border.width: 1
    border.color: Theme.borderStrong

    function projectEntries(model: var, count: int, revision: int): var {
        const list = [];
        for (let i = 0; i < count; ++i) {
            const entry = model.get !== undefined ? model.get(i) : model[i];
            if (!entry)
                continue;
            const searchIndex = [entry.title, entry.summary, entry.categoryTitle, entry.effectId,
                entry.keywords].join(" ").toLocaleLowerCase();
            list.push({
                effectId: entry.effectId,
                title: entry.title,
                summary: entry.summary || "",
                categoryId: entry.categoryId || "other",
                categoryTitle: entry.categoryTitle || qsTr("Other"),
                iconSource: entry.iconSource || "",
                available: entry.available !== false,
                searchIndex,
                words: searchIndex.split(/[^a-z0-9]+/)
            });
        }
        return list;
    }

    function indexCategories(items: var): var {
        const list = [{id: "all", title: qsTr("All")}];
        const seen = new Set();
        for (const entry of items) {
            if (seen.has(entry.categoryId))
                continue;
            seen.add(entry.categoryId);
            list.push({id: entry.categoryId, title: entry.categoryTitle});
        }
        return list;
    }

    function filterEntries(items: var, category: string, query: string): var {
        const terms = query.trim().toLocaleLowerCase().split(/\s+/);
        return items.filter(entry => (category === "all" || entry.categoryId === category)
            && terms.every(term => /^[a-z0-9]{1,2}$/.test(term)
                ? entry.words.some(word => word.startsWith(term)) : entry.searchIndex.includes(term)));
    }

    onCategoriesChanged: {
        if (!categories.some(category => category.id === selectedCategoryId))
            selectedCategoryId = "all";
    }

    onMatchesChanged: {
        if (effectList)
            effectList.currentIndex = matches.findIndex(entry => entry.available);
    }

    function startSearch(): void {
        selectedCategoryId = "all";
        searchField.clear();
        effectList.currentIndex = matches.findIndex(entry => entry.available);
        searchField.forceActiveFocus(Qt.PopupFocusReason);
    }

    function stepSelection(delta: int): void {
        for (let index = effectList.currentIndex + delta; index >= 0 && index < matches.length; index += delta) {
            if (!matches[index].available)
                continue;
            effectList.currentIndex = index;
            effectList.positionViewAtIndex(index, ListView.Contain);
            return;
        }
    }

    function addAt(index: int): void {
        const entry = matches[index];
        if (entry?.available)
            effectAddRequested(entry.effectId);
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.spaceMd
        spacing: Theme.spaceSm

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSm
            EchoIcon {
                size: 17
                source: "qrc:/EchoDesktop/icons/equalizer.svg"
                color: Theme.controlIconInk
            }
            Text {
                text: qsTr("Add effect")
                font.pixelSize: Theme.fontReading
                font.weight: Font.DemiBold
                color: Theme.textPrimary
            }
            Text {
                Layout.fillWidth: true
                text: catalog.targetTitle
                font.pixelSize: Theme.fontSection
                color: Theme.textSecondary
                elide: Text.ElideRight
                horizontalAlignment: Text.AlignRight
            }
        }

        EchoTextField {
            id: searchField
            objectName: "effectCatalogSearch"
            Layout.fillWidth: true
            placeholderText: qsTr("Search effects")
            Accessible.name: placeholderText
            Keys.onPressed: event => {
                if (searchField.inputMethodComposing)
                    return;
                if (event.key === Qt.Key_Down || event.key === Qt.Key_Up)
                    catalog.stepSelection(event.key === Qt.Key_Down ? 1 : -1);
                else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                    catalog.addAt(effectList.currentIndex);
                else
                    return;
                event.accepted = true;
            }
        }

        Flow {
            Layout.fillWidth: true
            Layout.preferredHeight: implicitHeight
            spacing: Theme.spaceXs

            Repeater {
                model: catalog.categories
                delegate: EchoButton {
                    required property var modelData
                    text: modelData.title
                    compact: true
                    ghost: true
                    selected: catalog.selectedCategoryId === modelData.id
                    implicitHeight: Theme.smallControlHeight
                    onClicked: catalog.selectedCategoryId = modelData.id
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: Theme.border
        }

        ListView {
            id: effectList
            objectName: "effectCatalogList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            model: catalog.matches
            spacing: Theme.spaceXs
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            reuseItems: true

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            delegate: ItemDelegate {
                id: row
                required property var modelData
                required property int index

                objectName: "effectChoice-" + modelData.effectId
                width: effectList.width - Theme.spaceSm
                implicitHeight: Math.max(47, implicitContentHeight + 2 * verticalPadding)
                horizontalPadding: Theme.spaceSm
                verticalPadding: Theme.spaceXs
                hoverEnabled: true
                enabled: modelData.available
                highlighted: index === effectList.currentIndex
                Accessible.name: modelData.title
                Accessible.description: modelData.summary
                onClicked: catalog.addAt(index)

                contentItem: RowLayout {
                    spacing: Theme.spaceSm

                    Rectangle {
                        Layout.preferredWidth: 29
                        Layout.preferredHeight: 29
                        radius: Theme.controlRadius
                        color: Theme.surfaceSubtle
                        EchoIcon {
                            anchors.centerIn: parent
                            source: row.modelData.iconSource
                            size: 16
                            color: row.enabled ? Theme.controlIconInk : Theme.textDisabled
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        Text {
                            Layout.fillWidth: true
                            text: row.modelData.title
                            color: row.enabled ? Theme.textPrimary : Theme.textMuted
                            font.pixelSize: Theme.fontBody
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.fillWidth: true
                            text: row.modelData.summary || row.modelData.categoryTitle
                            color: Theme.textSecondary
                            font.pixelSize: Theme.fontSection
                            elide: Text.ElideRight
                        }
                    }

                    EchoIcon {
                        visible: row.enabled
                        size: 15
                        source: "qrc:/EchoDesktop/icons/plus.svg"
                        color: Theme.controlIconInk
                    }

                    Text {
                        visible: !row.enabled
                        text: catalog.unavailableLabel
                        color: Theme.textMuted
                        font.pixelSize: Theme.fontMeta
                    }
                }
                background: Rectangle {
                    radius: Theme.controlRadius
                    color: row.down ? Theme.buttonGhostPressed
                        : row.highlighted ? Theme.selectedControlSurface
                        : row.hovered ? Theme.buttonGhostHover : Theme.transparent
                    border.width: row.visualFocus ? 1 : 0
                    border.color: Theme.focusRing
                    Behavior on color {
                        enabled: row.enabled && !row.down
                        ColorAnimation { duration: Theme.controlHoverMillis; easing.type: Easing.OutCubic }
                    }
                }
            }

            Text {
                anchors.centerIn: parent
                visible: effectList.count === 0
                text: qsTr("No effects found")
                color: Theme.textMuted
                font.pixelSize: Theme.fontBody
            }
        }
    }
}
