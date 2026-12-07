#include "models/WatchModel.h"

#include <QDateTime>
#include <QFile>
#include <QHash>
#include <QJsonDocument>
#include <QJsonValue>
#include <QTextStream>
#include <QUrl>
#include <cmath>

namespace {

constexpr int kMaxWatchHistoryPoints = 200;

QString compactScalar(const QJsonValue &v) {
    if (v.isNull() || v.isUndefined()) {
        return QStringLiteral("-");
    }
    if (v.isBool()) {
        return v.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    }
    if (v.isDouble()) {
        const double d = v.toDouble();
        if (d == static_cast<double>(static_cast<qint64>(d))) {
            return QString::number(static_cast<qint64>(d));
        }
        return QString::number(d);
    }
    if (v.isString()) {
        return v.toString();
    }
    return QString::fromUtf8(QJsonDocument(v.toObject()).toJson(QJsonDocument::Compact));
}

QString paletteColorForIndex(int idx) {
    static const char *kColors[] = {
        "#06B6D4", // cyan
        "#F97316", // orange
        "#10B981", // emerald
        "#8B5CF6", // violet
        "#F43F5E", // rose
        "#F59E0B", // amber
    };
    const int n = static_cast<int>(sizeof(kColors) / sizeof(kColors[0]));
    return QString::fromLatin1(kColors[((idx % n) + n) % n]);
}

bool isWritableKind(const QString &kind) {
    return kind == QStringLiteral("int") ||
           kind == QStringLiteral("float") ||
           kind == QStringLiteral("bool") ||
           kind == QStringLiteral("enum") ||
           kind == QStringLiteral("pointer");
}

QString csvEscape(const QString &s) {
    if (!s.contains(QLatin1Char(',')) && !s.contains(QLatin1Char('"')) && !s.contains(QLatin1Char('\n'))) {
        return s;
    }
    QString out = s;
    out.replace(QLatin1Char('"'), QStringLiteral("\"\""));
    return QLatin1Char('"') + out + QLatin1Char('"');
}

} // namespace

WatchModel::WatchModel(QObject *parent)
    : QAbstractListModel(parent)
    , m_epochMs(QDateTime::currentMSecsSinceEpoch()) {}

int WatchModel::rowCount(const QModelIndex &parent) const {
    if (parent.isValid()) {
        return 0;
    }
    return m_entries.size();
}

QVariant WatchModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() < 0 || index.row() >= m_entries.size()) {
        return {};
    }
    const Entry &e = m_entries.at(index.row());
    switch (role) {
    case ExprRole:         return e.expr;
    case AddressHexRole:   return e.addressHex;
    case TypeNameRole:     return e.typeName;
    case KindRole:         return e.kind;
    case DisplayRole:      return e.display;
    case HexRole:          return e.hex;
    case ErrorRole:        return e.error;
    case ChangedRole:      return e.changed;
    case ChangeSerialRole: return e.changeSerial;
    case HistoryRole:      return e.history;
    case TimestampsRole:   return e.timestamps;
    case PlotEnabledRole:  return e.plotEnabled;
    case SeriesColorRole:  return e.seriesColor;
    case WritableRole:     return e.writable;
    default:               return {};
    }
}

QHash<int, QByteArray> WatchModel::roleNames() const {
    return {
        {ExprRole,         "expr"},
        {AddressHexRole,   "addressHex"},
        {TypeNameRole,     "typeName"},
        {KindRole,         "kind"},
        {DisplayRole,      "display"},
        {HexRole,          "hex"},
        {ErrorRole,        "error"},
        {ChangedRole,      "changed"},
        {ChangeSerialRole, "changeSerial"},
        {HistoryRole,      "history"},
        {TimestampsRole,   "timestamps"},
        {PlotEnabledRole,  "plotEnabled"},
        {SeriesColorRole,  "seriesColor"},
        {WritableRole,     "writable"},
    };
}

void WatchModel::setPlotPaused(bool paused) {
    if (m_plotPaused != paused) {
        m_plotPaused = paused;
        emit plotPausedChanged();
    }
}

void WatchModel::clear() {
    if (m_entries.isEmpty()) {
        return;
    }
    beginResetModel();
    m_entries.clear();
    endResetModel();
    ++m_revision;
    emit countChanged();
    emit revisionChanged();
}

void WatchModel::setPlotEnabled(const QString &expr, bool enabled) {
    for (int i = 0; i < m_entries.size(); ++i) {
        if (m_entries.at(i).expr == expr) {
            if (m_entries.at(i).plotEnabled != enabled) {
                m_entries[i].plotEnabled = enabled;
                const QModelIndex idx = index(i);
                emit dataChanged(idx, idx, {PlotEnabledRole});
                ++m_revision;
                emit revisionChanged();
            }
            return;
        }
    }
}

QVariantList WatchModel::plotSeries() const {
    QVariantList out;
    for (const Entry &e : m_entries) {
        if (!e.plotEnabled || !e.error.isEmpty() || e.history.isEmpty()) {
            continue;
        }
        QVariantMap item;
        item.insert(QStringLiteral("expr"), e.expr);
        item.insert(QStringLiteral("color"), e.seriesColor);
        item.insert(QStringLiteral("typeName"), e.typeName);
        item.insert(QStringLiteral("values"), e.history);
        item.insert(QStringLiteral("timestamps"), e.timestamps);
        out.append(item);
    }
    return out;
}

bool WatchModel::exportCsv(const QString &filePathOrUrl) const {
    QString path = filePathOrUrl.trimmed();
    const QUrl url(path);
    if (url.isLocalFile()) {
        path = url.toLocalFile();
    }
    if (path.isEmpty()) {
        return false;
    }

    QList<const Entry *> channels;
    int maxLen = 0;
    for (const Entry &e : m_entries) {
        if (!e.history.isEmpty()) {
            channels.append(&e);
            maxLen = qMax(maxLen, e.history.size());
        }
    }
    if (channels.isEmpty()) {
        return false;
    }

    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Text | QIODevice::Truncate)) {
        return false;
    }

    QTextStream out(&file);
    out << "sample_index,elapsed_ms";
    for (const Entry *e : channels) {
        out << "," << csvEscape(e->expr);
    }
    out << "\n";

    const Entry *ref = channels.first();
    for (int r = 0; r < maxLen; ++r) {
        const qint64 ts = (r < ref->timestamps.size()) ? ref->timestamps.at(r).toLongLong() : static_cast<qint64>(r);
        out << r << "," << ts;
        for (const Entry *e : channels) {
            out << ",";
            if (r < e->history.size()) {
                out << QString::number(e->history.at(r).toDouble(), 'g', 12);
            }
        }
        out << "\n";
    }
    return true;
}

QStringList WatchModel::expressions() const {
    QStringList out;
    out.reserve(m_entries.size());
    for (const Entry &e : m_entries) {
        out.append(e.expr);
    }
    return out;
}

void WatchModel::updateFromSnapshot(const QJsonObject &watchObj, const QStringList &exprs) {
    QHash<QString, Entry> prevByExpr;
    for (const Entry &e : m_entries) {
        prevByExpr.insert(e.expr, e);
    }

    QStringList ordered = exprs;
    const QStringList keys = watchObj.keys();
    for (const QString &k : keys) {
        if (!ordered.contains(k)) {
            ordered.append(k);
        }
    }

    const qint64 nowRelMs = qMax<qint64>(0, QDateTime::currentMSecsSinceEpoch() - m_epochMs);
    QList<Entry> next;
    next.reserve(ordered.size());

    int plottedCount = 0;
    for (int i = 0; i < ordered.size(); ++i) {
        const QString &expr = ordered.at(i);
        const QJsonObject valObj = watchObj.value(expr).toObject();
        Entry e;
        e.expr = expr;
        e.addressHex = valObj.value(QStringLiteral("address_hex")).toString();
        e.typeName = valObj.value(QStringLiteral("type_name")).toString();
        e.kind = valObj.value(QStringLiteral("kind")).toString();
        e.error = valObj.value(QStringLiteral("error")).toString();
        e.hex = valObj.value(QStringLiteral("hex")).toString();
        e.writable = e.error.isEmpty() && isWritableKind(e.kind);

        if (valObj.contains(QStringLiteral("display")) && !valObj.value(QStringLiteral("display")).isNull()) {
            e.display = valObj.value(QStringLiteral("display")).toString();
        } else if (valObj.contains(QStringLiteral("value"))) {
            e.display = compactScalar(valObj.value(QStringLiteral("value")));
        } else {
            e.display = e.error.isEmpty() ? QStringLiteral("-") : QStringLiteral("<error>");
        }

        double numVal = 0.0;
        bool hasNumeric = false;
        if (e.error.isEmpty()) {
            bool numOk = false;
            numVal = e.display.toDouble(&numOk);
            if (!numOk && valObj.value(QStringLiteral("value")).isDouble()) {
                numVal = valObj.value(QStringLiteral("value")).toDouble();
                numOk = true;
            }
            if (numOk && std::isfinite(numVal)) {
                hasNumeric = true;
            }
        }

        auto prevIt = prevByExpr.constFind(expr);
        if (prevIt != prevByExpr.constEnd()) {
            e.changeSerial = prevIt.value().changeSerial;
            e.history = prevIt.value().history;
            e.timestamps = prevIt.value().timestamps;
            e.plotEnabled = prevIt.value().plotEnabled;
            e.seriesColor = prevIt.value().seriesColor;
            const bool valueChanged = (prevIt.value().display != e.display) || (prevIt.value().hex != e.hex);
            if (valueChanged) {
                e.changed = true;
                ++e.changeSerial;
            }
        } else {
            e.seriesColor = paletteColorForIndex(i);
            if (hasNumeric && plottedCount < 4) {
                e.plotEnabled = true;
            }
        }
        if (e.seriesColor.isEmpty()) {
            e.seriesColor = paletteColorForIndex(i);
        }
        if (e.plotEnabled) {
            ++plottedCount;
        }

        if (hasNumeric && !m_plotPaused) {
            e.history.append(numVal);
            e.timestamps.append(nowRelMs);
            while (e.history.size() > kMaxWatchHistoryPoints) {
                e.history.removeFirst();
            }
            while (e.timestamps.size() > kMaxWatchHistoryPoints) {
                e.timestamps.removeFirst();
            }
        }
        next.append(std::move(e));
    }

    beginResetModel();
    m_entries = std::move(next);
    endResetModel();
    ++m_revision;
    emit countChanged();
    emit revisionChanged();
}
