#pragma once

#include <QAbstractListModel>
#include <QJsonObject>
#include <QList>
#include <QString>
#include <QStringList>

class WatchModel : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
    Q_PROPERTY(bool plotPaused READ plotPaused WRITE setPlotPaused NOTIFY plotPausedChanged)
    Q_PROPERTY(int revision READ revision NOTIFY revisionChanged)

public:
    enum Roles {
        ExprRole = Qt::UserRole + 1,
        AddressHexRole,
        TypeNameRole,
        KindRole,
        DisplayRole,
        HexRole,
        ErrorRole,
        ChangedRole,
        ChangeSerialRole,
        HistoryRole,
        TimestampsRole,
        PlotEnabledRole,
        SeriesColorRole,
        WritableRole,
    };

    struct Entry {
        QString expr;
        QString addressHex;
        QString typeName;
        QString kind;
        QString display;
        QString hex;
        QString error;
        bool changed = false;
        int changeSerial = 0;
        QVariantList history;
        QVariantList timestamps;
        bool plotEnabled = false;
        QString seriesColor;
        bool writable = false;
    };

    explicit WatchModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    bool plotPaused() const { return m_plotPaused; }
    void setPlotPaused(bool paused);
    int revision() const { return m_revision; }

    Q_INVOKABLE void clear();
    Q_INVOKABLE void setPlotEnabled(const QString &expr, bool enabled);
    Q_INVOKABLE QVariantList plotSeries() const;
    Q_INVOKABLE bool exportCsv(const QString &filePathOrUrl) const;
    QStringList expressions() const;
    void updateFromSnapshot(const QJsonObject &watchObj, const QStringList &exprs);

signals:
    void countChanged();
    void plotPausedChanged();
    void revisionChanged();

private:
    QList<Entry> m_entries;
    bool m_plotPaused = false;
    int m_revision = 0;
    qint64 m_epochMs = 0;
};
