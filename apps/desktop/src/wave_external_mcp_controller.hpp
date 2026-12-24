//! Qt dispatch for the connected Wave window. Rust owns the MCP transport,
//! request identity and status receipts.
#pragma once

#include "echo-desktop-bridge/src/lib.rs.h"
#include <QObject>
#include <QTimer>
#include <QVariantMap>
#include <memory>

class WaveExternalMcpController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool connected READ connected NOTIFY connectionChanged)
    Q_PROPERTY(QString error READ error NOTIFY connectionChanged)

  public:
    explicit WaveExternalMcpController(QObject* parent = nullptr);
    bool connected() const {
        return static_cast<bool>(server_);
    }
    QString error() const {
        return error_;
    }

    Q_INVOKABLE bool connectCodex();
    Q_INVOKABLE void disconnectCodex();
    Q_INVOKABLE void publishContext(const QVariantMap& context);
    Q_INVOKABLE void
    report(const QString& id, const QString& status, const QVariantMap& receipt = {});

  signals:
    void connectionChanged();
    void proposalRequested(const QVariantMap& proposal);

  private:
    QString error_;
    QTimer queue_;
    std::unique_ptr<rust::Box<echo::desktop::WaveExternalMcp>> server_;
};
