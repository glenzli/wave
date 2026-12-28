//! Qt facade for Wave's project-local model conversation.
#pragma once
#include "echo-desktop-bridge/src/lib.rs.h"
#include <QFutureWatcher>
#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVariantMap>
#include <memory>

class WaveAssistantController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(QString error READ error NOTIFY stateChanged)
    Q_PROPERTY(QVariantList exchanges READ exchanges NOTIFY historyChanged)
    Q_PROPERTY(QVariantMap models READ models NOTIFY modelsChanged)
    Q_PROPERTY(QVariantMap modelErrors READ modelErrors NOTIFY modelsChanged)
    Q_PROPERTY(QString loadingModelProvider READ loadingModelProvider NOTIFY stateChanged)
    Q_PROPERTY(QVariantMap settings READ settings NOTIFY settingsChanged)
  public:
    explicit WaveAssistantController(const QString& catalog, QObject* parent = nullptr);
    ~WaveAssistantController() override;
    bool busy() const {
        return busy_;
    }
    QString error() const {
        return error_;
    }
    QVariantList exchanges() const {
        return exchanges_;
    }
    QVariantMap models() const {
        return models_;
    }
    QVariantMap modelErrors() const {
        return model_errors_;
    }
    QString loadingModelProvider() const {
        return loading_model_provider_;
    }
    QVariantMap settings() const {
        return settings_;
    }
    Q_INVOKABLE void loadModels(const QString& provider);
    Q_INVOKABLE void configure(const QString& provider, const QString& executable);
    Q_INVOKABLE void
    selectModel(const QString& provider, const QString& model, const QString& effort);
    Q_INVOKABLE void send(const QString& message, const QVariantMap& context);
    Q_INVOKABLE void cancel();
    Q_INVOKABLE bool validate(const QString& id, const QVariantMap& context);
    Q_INVOKABLE bool resolve(
        const QString& id,
        const QString& status,
        const QVariantList& clipIds = QVariantList(),
        const QVariantList& dialogueRanges = QVariantList(),
        const QVariantList& roughCutRanges = QVariantList()
    );
    Q_INVOKABLE void newConversation();
    Q_INVOKABLE QString fingerprint(const QString& context) const;
  signals:
    void stateChanged();
    void historyChanged();
    void modelsChanged();
    void settingsChanged();
    void projectChanged();

  private:
    struct Result {
        QString kind;
        QString provider;
        QString json;
        QString error;
    };
    void begin(const QString& kind, const QString& provider, const QString& value = {});
    void readHistory(const QString& value);
    void saveSettings();
    std::unique_ptr<rust::Box<echo::desktop::WaveAssistant>> assistant_;
    QFutureWatcher<Result> watcher_;
    QVariantList exchanges_;
    QVariantMap models_, model_errors_, settings_;
    QString error_, loading_model_provider_;
    bool busy_ = false;
};
