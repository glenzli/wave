//! Draws a visible timeline slice from the arrangement's immutable waveform buckets.
#pragma once

#include <QColor>
#include <QJSValue>
#include <QQuickItem>
#include <QSGGeometry>
#include <QVector>

class AssemblyClipWaveform : public QQuickItem {
    Q_OBJECT
    Q_PROPERTY(QJSValue levels READ levels WRITE setLevels NOTIFY levelsChanged)
    Q_PROPERTY(qreal viewStartRatio READ viewStartRatio WRITE setViewStartRatio NOTIFY rangeChanged)
    Q_PROPERTY(qreal viewEndRatio READ viewEndRatio WRITE setViewEndRatio NOTIFY rangeChanged)
    Q_PROPERTY(QColor fillColor MEMBER fill_color_ NOTIFY colorsChanged)
    Q_PROPERTY(QColor centerLineColor MEMBER center_line_color_ NOTIFY colorsChanged)

  public:
    explicit AssemblyClipWaveform(QQuickItem* parent = nullptr);
    static void registerQmlType();
    [[nodiscard]] QJSValue levels() const {
        return levels_;
    }
    [[nodiscard]] qreal viewStartRatio() const {
        return start_ratio_;
    }
    [[nodiscard]] qreal viewEndRatio() const {
        return end_ratio_;
    }
    void setLevels(const QJSValue& levels);
    void setViewStartRatio(qreal ratio);
    void setViewEndRatio(qreal ratio);

  signals:
    void levelsChanged();
    void rangeChanged();
    void colorsChanged();

  protected:
    void geometryChange(const QRectF& next, const QRectF& previous) override;
    void updatePolish() override;
    QSGNode* updatePaintNode(QSGNode* old, UpdatePaintNodeData*) override;

  private:
    QJSValue levels_;
    qreal start_ratio_ = 0;
    qreal end_ratio_ = 1;
    QColor fill_color_;
    QColor center_line_color_;
    QVector<QSGGeometry::Point2D> vertices_;
};
