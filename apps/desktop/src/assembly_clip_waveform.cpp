#include "assembly_clip_waveform.hpp"

#include <QPainter>
#include <QQuickWindow>
#include <QSGFlatColorMaterial>
#include <QSGImageNode>
#include <QSGRendererInterface>
#include <QSGSimpleRectNode>
#include <QtQml/qqml.h>
#include <algorithm>
#include <cmath>

#include "echo-desktop-bridge/src/lib.rs.h"

AssemblyClipWaveform::AssemblyClipWaveform(QQuickItem* parent) : QQuickItem(parent) {
    setFlag(ItemHasContents);
    connect(this, &AssemblyClipWaveform::colorsChanged, this, [this] { update(); });
}

void AssemblyClipWaveform::registerQmlType() {
    qmlRegisterType<AssemblyClipWaveform>("EchoDesktop", 0, 1, "AssemblyClipWaveform");
}

void AssemblyClipWaveform::setLevels(const QJSValue& levels) {
    if (levels_.strictlyEquals(levels))
        return;
    levels_ = levels;
    polish();
    emit levelsChanged();
}

void AssemblyClipWaveform::setSourceData(const QVariant& data) {
    const auto waveform = data.value<SourceWaveformData>();
    if (source_data_ == waveform)
        return;
    source_data_ = waveform;
    polish();
    emit levelsChanged();
}

void AssemblyClipWaveform::setViewStartRatio(qreal ratio) {
    if (start_ratio_ == ratio)
        return;
    start_ratio_ = ratio;
    polish();
    emit rangeChanged();
}

void AssemblyClipWaveform::setViewEndRatio(qreal ratio) {
    if (end_ratio_ == ratio)
        return;
    end_ratio_ = ratio;
    polish();
    emit rangeChanged();
}

void AssemblyClipWaveform::setSourceDurationMillis(qreal millis) {
    if (source_duration_millis_ == millis)
        return;
    source_duration_millis_ = millis;
    polish();
    emit rangeChanged();
}

void AssemblyClipWaveform::setNormalize(bool normalize) {
    if (normalize_ == normalize)
        return;
    normalize_ = normalize;
    polish();
    emit normalizeChanged();
}

void AssemblyClipWaveform::geometryChange(const QRectF& next, const QRectF& previous) {
    QQuickItem::geometryChange(next, previous);
    if (next.size() != previous.size())
        polish();
}

void AssemblyClipWaveform::updatePolish() {
    vertices_.clear();
    update();
    if ((!source_data_ && !levels_.isArray()) || width() <= 0 || height() <= 0
        || !std::isfinite(start_ratio_) || !std::isfinite(end_ratio_) || end_ratio_ <= start_ratio_)
        return;

    const auto start = std::clamp(start_ratio_, 0.0, 1.0);
    const auto end = std::max(start + 0.000001, std::min(end_ratio_, 1.0));
    const auto visible = end - start;
    QJSValue mins, maxs;
    const echo::desktop::WaveformLevelWire* native_level = nullptr;
    int buckets = 0;
    qreal source_buckets = 0;
    const bool has_source_time =
        source_duration_millis_ > 0 && std::isfinite(source_duration_millis_);
    // Match the existing waveform pyramid selection. Keep the finest level
    // when the visible part of the source has fewer buckets than pixels.
    if (source_data_) {
        const auto rate = source_data_->canonical_sample_rate;
        for (auto i = source_data_->levels.size(); i > 0; --i) {
            const auto& level = source_data_->levels[i - 1];
            if (level.mins.empty() || level.mins.size() != level.maxs.size())
                continue;
            native_level = &level;
            buckets = static_cast<int>(level.mins.size());
            // Coarser levels can omit a partial final bucket. Their physical
            // duration keeps peaks on the same ruler as the cut controls.
            source_buckets =
                has_source_time && level.samples_per_bucket > 0 && rate > 0
                    ? source_duration_millis_ * rate / (1000.0 * level.samples_per_bucket)
                    : buckets;
            if (source_buckets * visible >= width())
                break;
        }
    } else {
        for (int i = levels_.property(QStringLiteral("length")).toInt() - 1; i >= 0; --i) {
            const auto level = levels_.property(static_cast<quint32>(i));
            const auto lower = level.property(QStringLiteral("mins"));
            const auto upper = level.property(QStringLiteral("maxs"));
            const auto count = lower.property(QStringLiteral("length")).toInt();
            if (count <= 0 || upper.property(QStringLiteral("length")).toInt() != count)
                continue;
            mins = lower;
            maxs = upper;
            buckets = count;
            source_buckets = count;
            if (buckets * visible >= width())
                break;
        }
    }
    if (buckets == 0)
        return;

    const auto visible_start_bucket = start * source_buckets;
    const auto visible_end_bucket = end * source_buckets;
    if (has_source_time && visible_start_bucket >= buckets)
        return;
    const auto first = static_cast<int>(std::min(visible_start_bucket, qreal(buckets - 1)));
    const auto last = std::max(
        first,
        static_cast<int>(std::ceil(std::min(visible_end_bucket, qreal(buckets)))) - 1
    );
    const auto points = std::max(2, last - first + 1);
    vertices_.resize(2 * points);
    float peak = 0;
    for (int i = 0; i < points; ++i) {
        const auto bucket = static_cast<quint32>(std::min(last, first + i));
        const auto low = native_level ? native_level->mins[bucket]
                                      : static_cast<float>(mins.property(bucket).toNumber());
        const auto high = native_level ? native_level->maxs[bucket]
                                       : static_cast<float>(maxs.property(bucket).toNumber());
        qreal x = width() * i / (points - 1);
        if (has_source_time) {
            const auto edge = i == 0 ? qreal(first) : i == points - 1 ? last + 1.0 : bucket + 0.5;
            x = width()
                * std::clamp((edge - visible_start_bucket) / (visible * source_buckets), 0.0, 1.0);
        }
        vertices_[2 * i].set(static_cast<float>(x), low);
        vertices_[2 * i + 1].set(static_cast<float>(x), high);
        peak = std::max({peak, std::abs(low), std::abs(high)});
    }
    const auto normalizer = normalize_ ? std::max(0.05F, peak * 1.08F) : 1.0F;
    const auto center = static_cast<float>(height() / 2);
    const auto scale = std::max(1.0F, center - 4.0F);
    for (auto& vertex : vertices_) {
        const auto amplitude = std::pow(std::min(std::abs(vertex.y) / normalizer, 1.0F), 0.8F);
        vertex.y = center + std::copysign(amplitude * scale, vertex.y);
    }
}

QSGNode* AssemblyClipWaveform::updatePaintNode(QSGNode* old, UpdatePaintNodeData*) {
    if (vertices_.isEmpty()) {
        delete old;
        return nullptr;
    }
    auto line_color = center_line_color_;
    line_color.setAlphaF(line_color.alphaF() * 0.42F);
    auto fill_color = fill_color_;
    fill_color.setAlphaF(fill_color.alphaF() * 0.88F);
    const QRectF center_line(0, height() / 2, width(), 1);

    // The software scene graph accepts image textures but does not draw
    // custom triangle strips. Use the same projected envelope there.
    if (window()->rendererInterface()->graphicsApi() == QSGRendererInterface::Software) {
        const auto ratio = window()->effectiveDevicePixelRatio();
        const auto pixels = (size() * ratio).toSize().expandedTo(QSize(1, 1));
        QImage image(pixels, QImage::Format_ARGB32_Premultiplied);
        image.setDevicePixelRatio(ratio);
        image.fill(Qt::transparent);
        QPolygonF envelope;
        envelope.reserve(vertices_.size());
        for (qsizetype i = 0; i < vertices_.size(); i += 2)
            envelope.append(QPointF(vertices_[i].x, vertices_[i].y));
        for (qsizetype i = vertices_.size() - 1; i > 0; i -= 2)
            envelope.append(QPointF(vertices_[i].x, vertices_[i].y));
        {
            QPainter painter(&image);
            painter.fillRect(center_line, line_color);
            painter.setPen(Qt::NoPen);
            painter.setBrush(fill_color);
            painter.drawPolygon(envelope);
        }
        auto* node = old ? static_cast<QSGImageNode*>(old) : window()->createImageNode();
        node->setOwnsTexture(true);
        node->setTexture(window()->createTextureFromImage(image));
        node->setRect(boundingRect());
        return node;
    }

    // Only the projected points cross to the scene graph. The JS source
    // remains on the GUI thread, and scrolling never creates a raster image.
    auto* root = old;
    if (!root) {
        root = new QSGNode;
        root->appendChildNode(new QSGSimpleRectNode);
        auto* strip = new QSGGeometryNode;
        auto* geometry = new QSGGeometry(QSGGeometry::defaultAttributes_Point2D(), 0);
        geometry->setDrawingMode(QSGGeometry::DrawTriangleStrip);
        strip->setGeometry(geometry);
        strip->setMaterial(new QSGFlatColorMaterial);
        strip->setFlag(QSGNode::OwnsGeometry);
        strip->setFlag(QSGNode::OwnsMaterial);
        root->appendChildNode(strip);
    }
    auto* center = static_cast<QSGSimpleRectNode*>(root->firstChild());
    center->setRect(center_line);
    center->setColor(line_color);
    auto* strip = static_cast<QSGGeometryNode*>(center->nextSibling());
    auto* geometry = strip->geometry();
    if (geometry->vertexCount() != vertices_.size())
        geometry->allocate(static_cast<int>(vertices_.size()));
    std::copy(vertices_.cbegin(), vertices_.cend(), geometry->vertexDataAsPoint2D());
    static_cast<QSGFlatColorMaterial*>(strip->material())->setColor(fill_color);
    strip->markDirty(QSGNode::DirtyGeometry | QSGNode::DirtyMaterial);
    return root;
}
