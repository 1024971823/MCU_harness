#pragma once

#include <QAbstractListModel>
#include <QJsonArray>
#include <QList>
#include <QString>

class SessionModel : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)

public:
    enum Roles {
        SessionIdRole = Qt::UserRole + 1,
        PathRole,
        MessageCountRole,
        UpdatedAtRole,
        UpdatedAtTextRole,
        RelativeTimeRole,
        PreviewRole,
        IsCurrentRole,
        TitleRole,
        ArchivedRole,
        PinnedRole,
        TagsRole,
    };

    struct Entry {
        QString sessionId;
        QString path;
        int messageCount = 0;
        double updatedAt = 0.0;
        QString updatedAtText;
        QString relativeTime;
        QString preview;
        bool isCurrent = false;
        QString title;
        bool archived = false;
        bool pinned = false;
        QStringList tags;
    };

    explicit SessionModel(QObject *parent = nullptr);

    int rowCount(const QModelIndex &parent = QModelIndex()) const override;
    QVariant data(const QModelIndex &index, int role = Qt::DisplayRole) const override;
    QHash<int, QByteArray> roleNames() const override;

    Q_INVOKABLE void clear();
    void updateSessions(const QJsonArray &sessionsArr, const QString &currentSessionId);
    void setCurrentSessionId(const QString &currentSessionId);
    void updateSessionMetaLocal(const QString &sessionId,
                                bool hasArchived,
                                bool archived,
                                bool hasPinned,
                                bool pinned,
                                bool hasTitle,
                                const QString &title,
                                bool hasTags,
                                const QStringList &tags);
    void removeSessionLocal(const QString &sessionId);
    void refreshLocalization();

signals:
    void countChanged();

private:
    QList<Entry> m_entries;
    QString m_currentSessionId;
};
