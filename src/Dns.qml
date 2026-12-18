pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Caelestia.Config
import Caelestia.I18n
import qs.components
import qs.components.controls
import qs.services
import qs.utils

ColumnLayout {
    id: root

    required property PopoutState popouts

    readonly property var presets: ({
            "cloudflare": ["1.1.1.1", "1.0.0.1"],
            "google": ["8.8.8.8", "8.8.4.4"],
            "quad9": ["9.9.9.9", "149.112.112.112"],
            "adguard": ["94.140.14.14", "94.140.15.15"]
        })

    readonly property var providers: [
        {
            key: "auto",
            label: Tr.tr("Automatic (DHCP)"),
            detail: Tr.tr("Use DNS from the network")
        },
        {
            key: "cloudflare",
            label: "Cloudflare",
            detail: "1.1.1.1, 1.0.0.1"
        },
        {
            key: "google",
            label: "Google",
            detail: "8.8.8.8, 8.8.4.4"
        },
        {
            key: "quad9",
            label: "Quad9",
            detail: "9.9.9.9, 149.112.112.112"
        },
        {
            key: "adguard",
            label: "AdGuard",
            detail: "94.140.14.14, 94.140.15.15"
        },
        {
            key: "custom",
            label: Tr.tr("Custom"),
            detail: Tr.tr("Enter your own DNS servers")
        }
    ]

    property string connectionName: ""
    property string ipMethod: "auto"
    property string address: ""
    property string gateway: ""
    property string currentDns: ""
    property bool ignoreAutoDns: false
    property bool loaded: false
    property bool busy: false
    property string error: ""
    property bool customOpen: false

    readonly property string currentKey: {
        if (!root.loaded)
            return "";
        if (!root.ignoreAutoDns)
            return "auto";
        const list = root.dnsList(root.currentDns);
        if (list.length === 0)
            return "auto";
        for (const key of ["cloudflare", "google", "quad9", "adguard"]) {
            if (root.sameServers(list, root.presets[key]))
                return key;
        }
        return "custom";
    }
    readonly property bool customShown: root.customOpen || root.currentKey === "custom"
    readonly property bool canApply: root.loaded && root.connectionName.length > 0 && !root.busy

    spacing: Tokens.spacing.extraSmall
    width: Tokens.sizes.bar.networkWidth

    function dnsList(text: string): list<string> {
        return String(text || "").split(/[\s,]+/).map(s => s.trim()).filter(s => s.length > 0);
    }

    function sameServers(a: list<string>, b: list<string>): bool {
        if (a.length !== b.length)
            return false;
        const sa = [...a].sort();
        const sb = [...b].sort();
        return sa.every((v, i) => v === sb[i]);
    }

    function validServer(server: string): bool {
        if (/^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$/.test(server))
            return true;
        // Loose IPv6 check: hex groups and colons only
        return server.includes(":") && /^[0-9a-fA-F:]+$/.test(server) && server.split("::").length <= 2;
    }

    function rowActive(key: string): bool {
        if (root.customOpen)
            return key === "custom";
        return root.currentKey === key;
    }

    function parseActiveConnection(text: string): string {
        const lines = String(text || "").trim().split("\n").filter(line => line.trim().length > 0);
        for (const raw of lines) {
            const line = raw.trim();
            const m = line.match(/^(.*):([^:]+)$/);
            if (!m)
                continue;
            const type = m[2];
            if (type === "802-3-ethernet" || type === "802-11-wireless" || type === "ethernet" || type === "wifi")
                return m[1].replace(/\\:/g, ":").replace(/\\\\/g, "\\");
        }
        return "";
    }

    function loadConnection(): void {
        root.loaded = false;
        root.error = "";
        activeConnProc.running = true;
    }

    function onActiveConnections(text: string): void {
        let conn = root.parseActiveConnection(text);
        if (!conn)
            conn = Nmcli.activeEthernet?.connection || Nmcli.active?.ssid || "";
        root.connectionName = conn;
        if (!conn) {
            root.loaded = true;
            root.error = Tr.tr("No active connection");
            return;
        }
        root.loadConfig();
    }

    function loadConfig(): void {
        if (!root.connectionName) {
            root.loaded = true;
            return;
        }
        Nmcli.getIpv4Config(root.connectionName, cfg => {
            if (!cfg) {
                root.loaded = true;
                root.error = Tr.tr("Could not read the current DNS settings");
                return;
            }
            root.ipMethod = cfg.method;
            root.address = cfg.address;
            root.gateway = cfg.gateway;
            root.currentDns = cfg.dns;
            root.ignoreAutoDns = cfg.ignoreAutoDns;
            root.loaded = true;
            if (root.customShown)
                customField.text = cfg.dns;
        });
    }

    function applyServers(servers: list<string>, markCustom: bool): void {
        if (root.busy || !root.loaded)
            return;
        if (!root.connectionName) {
            root.error = Tr.tr("No active connection");
            return;
        }
        root.busy = true;
        root.error = "";
        const manual = root.ipMethod === "manual";
        Nmcli.setIpv4Config(root.connectionName, {
            method: manual ? "manual" : (servers.length > 0 ? "auto-dns" : "auto"),
            address: manual ? root.address : "",
            gateway: manual ? root.gateway : "",
            dns: servers.join(", ")
        }, result => {
            root.busy = false;
            if (!(result && result.success)) {
                root.error = Tr.tr("Failed to change DNS settings: %1").arg(result?.error?.trim() || Tr.tr("unknown error"));
                return;
            }
            root.customOpen = markCustom;
            if (!markCustom)
                customField.text = "";
            root.loadConfig();
        });
    }

    function selectProvider(key: string): void {
        if (key === "custom") {
            root.customOpen = true;
            root.error = "";
            customField.text = root.currentKey === "custom" ? root.currentDns : "";
            Qt.callLater(() => customField.forceActiveFocus());
            return;
        }
        root.customOpen = false;
        customField.text = "";
        root.applyServers(root.presets[key] ?? [], false);
    }

    function applyCustom(): void {
        const servers = root.dnsList(customField.text);
        if (servers.length === 0) {
            customField.isError = true;
            root.error = Tr.tr("Enter at least one DNS server");
            return;
        }
        if (!servers.every(server => root.validServer(server))) {
            customField.isError = true;
            root.error = Tr.tr("Enter valid IPv4 or IPv6 addresses");
            return;
        }
        customField.isError = false;
        root.applyServers(servers, true);
    }

    Component.onCompleted: root.loadConnection()

    Process {
        id: activeConnProc

        command: ["nmcli", "-t", "-f", "NAME,TYPE", "connection", "show", "--active"]
        stdout: StdioCollector {
            onStreamFinished: root.onActiveConnections(text)
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) {
                root.loaded = true;
                root.error = Tr.tr("Could not query NetworkManager");
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: Tokens.padding.medium
        Layout.rightMargin: Tokens.padding.extraSmall
        spacing: Tokens.spacing.small

        StyledText {
            text: Tr.tr("DNS")
            font: Tokens.font.body.builders.medium.weight(Font.Medium).build()
        }

        Item {
            Layout.fillWidth: true
        }

        CircularIndicator {
            Layout.preferredWidth: 18
            Layout.preferredHeight: 18
            implicitSize: 18
            visible: root.busy || !root.loaded
            running: visible
        }
    }

    StyledText {
        Layout.fillWidth: true
        Layout.rightMargin: Tokens.padding.extraSmall
        text: {
            if (!root.loaded)
                return Tr.tr("Reading current DNS settings…");
            if (!root.connectionName)
                return Tr.tr("No active connection");
            return Tr.tr("Connection: %1").arg(root.connectionName);
        }
        color: Colours.palette.m3onSurfaceVariant
        font: Tokens.font.body.small
        elide: Text.ElideRight
    }

    ColumnLayout {
        Layout.fillWidth: true
        Layout.topMargin: Tokens.spacing.small
        spacing: Tokens.spacing.extraSmall / 2

        Repeater {
            model: root.providers

            delegate: StyledRect {
                id: providerRow

                required property var modelData
                readonly property bool active: root.rowActive(modelData.key)

                Layout.fillWidth: true
                implicitHeight: rowLayout.implicitHeight + Tokens.padding.small * 2
                radius: Tokens.rounding.medium
                color: active ? Colours.palette.m3secondaryContainer : "transparent"

                StateLayer {
                    anchors.fill: parent
                    radius: providerRow.radius
                    enabled: root.canApply
                    onClicked: root.selectProvider(providerRow.modelData.key)
                }

                RowLayout {
                    id: rowLayout

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: Tokens.padding.medium
                    anchors.rightMargin: Tokens.padding.medium
                    spacing: Tokens.spacing.medium

                    MaterialIcon {
                        Layout.alignment: Qt.AlignVCenter
                        text: providerRow.active ? "radio_button_checked" : "radio_button_unchecked"
                        color: providerRow.active ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
                        fontStyle: Tokens.font.icon.medium
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0

                        StyledText {
                            Layout.fillWidth: true
                            text: providerRow.modelData.label
                            font: Tokens.font.body.small
                            elide: Text.ElideRight
                        }

                        StyledText {
                            Layout.fillWidth: true
                            visible: !!providerRow.modelData.detail
                            text: providerRow.modelData.detail
                            color: Colours.palette.m3onSurfaceVariant
                            font: Tokens.font.label.small
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }

    StyledTextField {
        id: customField

        Layout.fillWidth: true
        Layout.topMargin: Tokens.spacing.small
        visible: root.customShown
        enabled: root.canApply
        type: StyledTextField.Filled
        placeholderText: Tr.tr("DNS servers")
        leadingIcon: "dns"
        supportingText: Tr.tr("Comma-separated, e.g. 1.1.1.1, 1.0.0.1")
        errorText: Tr.tr("Enter valid DNS server addresses")
        inputMethodHints: Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
        onTextEdited: {
            customField.isError = false;
            root.error = "";
        }
        onAccepted: root.applyCustom()
    }

    IconTextButton {
        Layout.fillWidth: true
        Layout.topMargin: Tokens.spacing.extraSmall
        visible: root.customShown
        text: Tr.tr("Apply custom DNS")
        icon: "check"
        disabled: !root.canApply
        inactiveColour: Colours.palette.m3primaryContainer
        inactiveOnColour: Colours.palette.m3onPrimaryContainer
        onClicked: root.applyCustom()
    }

    StyledText {
        Layout.fillWidth: true
        Layout.topMargin: Tokens.spacing.extraSmall
        Layout.rightMargin: Tokens.padding.extraSmall
        visible: root.error.length > 0
        text: root.error
        color: Colours.palette.m3error
        font: Tokens.font.label.small
        wrapMode: Text.Wrap
    }
}
