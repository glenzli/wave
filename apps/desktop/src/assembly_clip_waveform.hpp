//! Draws a visible timeline slice from immutable waveform buckets.
#pragma once

#include <QColor>
#include <QJSValue>
#include <QQuickItem>
#include <QSGGeometry>
#include <QVariant>
#include <QVector>

#include "source_waveform_data.hpp"

class AssemblyClipWaveform : public QQuickItem {
    Q_OBJECT
    Q_PROPERTY(QJSValue levels READ levels WRITE setLevels NOTIFY levelsChanged)
    Q_PROPERTY(QVariant sourceData READ sourceData WRITE setSourceData NOTIFY levelsChanged)
    Q_PROPERTY(qreal viewStartRatio READ viewStartRatio WRITE setViewStartRatio NOTIFY rangeChanged)
    Q_PROPERTY(qreal viewEndRatio READ viewEndRatio WRITE setViewEndRatio NOTIFY rangeChanged)
    Q_PROPERTY(
        qreal sourceDurationMillis READ sourceDurationMillis WRITE setSourceDurationMillis NOTIFY
            rangeChanged
    )
    Q_PROPERTY(bool normalize READ normalize WRITE setNormalize NOTIFY normalizeChanged)
    Q_PROPERTY(QColor fillColor MEMBER fill_color_ NOTIFY colorsChanged)
    Q_PROPERTY(QColor centerLineColor MEMBER center_line_color_ NOTIFY colorsChanged)

  public:
    explicit AssemblyClipWaveform(QQuickItem* parent = nullptr);
    static void registerQmlType();
    [[nodiscard]] QJSValue levels() const {
        return levels_;
    }
    [[nodiscard]] QVariant sourceData() const {
        return source_data_ ? QVariant::fromValue(source_data_) : QVariant{};
    }
    [[nodiscard]] qreal viewStartRatio() const {
        return start_ratio_;
    }
    [[nodiscard]] qreal viewEndRatio() const {
        return end_ratio_;
    }
    [[nodiscard]] qreal sourceDurationMillis() const {
        return source_duration_millis_;
    }
    [[nodiscard]] bool normalize() const {
        return normalize_;
    }
    void setLevels(const QJSValue& levels);
    void setSourceData(const QVariant& data);
    void setViewStartRatio(qreal ratio);
    void setViewEndRatio(qreal ratio);
    void setSourceDurationMillis(qreal millis);
    void setNormalize(bool normalize);

  signals:
    void levelsChanged();
    void rangeChanged();
    void colorsChanged();
    void normalizeChanged();

  protected:
    void geometryChange(const QRectF& next, const QRectF& previous) override;
    void updatePolish() override;
    QSGNode* updatePaintNode(QSGNode* old, UpdatePaintNodeData*) override;

  private:
    QJSValue levels_;
    SourceWaveformData source_data_;
    qreal start_ratio_ = 0;
    qreal end_ratio_ = 1;
    qreal source_duration_millis_ = 0;
    bool normalize_ = true;
    QColor fill_color_;
    QColor center_line_color_;
    QVector<QSGGeometry::Point2D> vertices_;
};
