#include "wave_external_mcp_controller.hpp"
#include <QDir>
#include <QJsonDocument>
#include <rust/cxx.h>

WaveExternalMcpController::WaveExternalMcpController(QObject* parent) : QObject(parent) {
    queue_.setInterval(80);
    connect(&queue_, &QTimer::timeout, this, [this] {
        const auto pending = (*server_)->wave_external_mcp_take();
        if (!pending.empty())
            emit proposalRequested(
                QJsonDocument::fromJson(
                    QByteArray(pending.data(), static_cast<qsizetype>(pending.size()))
                )
                    .toVariant()
                    .toMap()
            );
    });
}

bool WaveExternalMcpController::connectCodex() {
    if (server_)
        return true;
    auto directory = qEnvironmentVariable("CODEX_HOME");
    if (directory.isEmpty())
        directory = QDir::home().filePath(QStringLiteral(".codex"));
    try {
        server_ = std::make_unique<rust::Box<echo::desktop::WaveExternalMcp>>(
            echo::desktop::wave_external_mcp_start(
                QDir(directory).filePath(QStringLiteral("config.toml")).toStdString()
            )
        );
        error_.clear();
        queue_.start();
    } catch (const rust::Error& error) {
        const auto code = QString::fromUtf8(error.what());
        if (code == QStringLiteral("port_unavailable"))
            error_ =
                tr("The Wave MCP port is already in use. Disconnect the other Wave window first.");
        else if (code == QStringLiteral("wave_registration_conflict"))
            error_ = tr("Codex already has a different Wave MCP registration.");
        else
            error_ = tr("Wave could not register MCP in the Codex configuration.");
    }
    emit connectionChanged();
    return connected();
}

void WaveExternalMcpController::disconnectCodex() {
    queue_.stop();
    server_.reset();
    error_.clear();
    emit connectionChanged();
}

void WaveExternalMcpController::publishContext(const QVariantMap& context) {
    if (!server_)
        return;
    try {
        const auto json = context.isEmpty()
                              ? QByteArray("null")
                              : QJsonDocument::fromVariant(context).toJson(QJsonDocument::Compact);
        (*server_)->wave_external_mcp_context(json.toStdString());
    } catch (const rust::Error&) {
        // No stale context may stay writable after a malformed Qt projection.
        (*server_)->wave_external_mcp_context("null");
    }
}

void WaveExternalMcpController::report(
    const QString& id,
    const QString& status,
    const QVariantMap& receipt
) {
    if (!server_)
        return;
    try {
        (*server_)->wave_external_mcp_report(
            id.toStdString(),
            status.toStdString(),
            QJsonDocument::fromVariant(receipt).toJson(QJsonDocument::Compact).toStdString()
        );
    } catch (const rust::Error&) {
        // UI acceptance is authoritative even if the external session has ended.
    }
}
