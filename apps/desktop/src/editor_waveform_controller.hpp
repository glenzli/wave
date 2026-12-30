//! Loads and reuses the waveform for the currently selected single source.
#pragma once

#include <QCache>
#include <QObject>
#include <QString>
#include <QThreadPool>
#include <QVariantList>

#include "source_waveform_data.hpp"

class EditorWaveformController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString readyKey READ readyKey NOTIFY waveformChanged)
    Q_PROPERTY(QVariant waveform READ waveform NOTIFY waveformChanged)
    Q_PROPERTY(bool detailReady READ detailReady NOTIFY waveformChanged)

  public:
    EditorWaveformController(QString catalogPath, QString cacheRoot);
    ~EditorWaveformController() override;

    Q_INVOKABLE void setSource(QString assetId, QString key);
    Q_INVOKABLE QVariantList inspectWaveform() const;
    [[nodiscard]] QString readyKey() const {
        return ready_key_;
    }
    [[nodiscard]] QVariant waveform() const {
        return waveform_ ? QVariant::fromValue(waveform_) : QVariant{};
    }
    [[nodiscard]] bool detailReady() const {
        return detail_ready_;
    }

  signals:
    void waveformChanged();

  private:
    void requestNext();
    void showWaveform(const QString& key, SourceWaveformData waveform, bool detailReady);

    const QString catalog_path_;
    const QString cache_root_;
    QThreadPool pool_;
    QCache<QString, SourceWaveformData> recent_{16 * 1024 * 1024};
    QString requested_id_;
    QString requested_key_;
    QString ready_key_;
    SourceWaveformData waveform_;
    bool loading_ = false;
    bool detail_ready_ = false;
};
