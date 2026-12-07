#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantMap>

class AppInfo;
class AppSettings;
class AuditModel;
class ConversationModel;
class DiagnosticsService;
class EngineClient;
class LogModel;
class PlaybookModel;
class QFileSystemWatcher;
class QTimer;
class RtosHazardModel;
class RtosTaskModel;
class SessionModel;
class UpdateManager;
class WatchModel;

class WorkbenchController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString engineStatus READ engineStatus NOTIFY engineStatusChanged)
    Q_PROPERTY(QString engineError READ engineError NOTIFY engineStatusChanged)
    Q_PROPERTY(bool turnRunning READ turnRunning NOTIFY turnRunningChanged)
    Q_PROPERTY(QString agentPhase READ agentPhase NOTIFY agentPhaseChanged)
    Q_PROPERTY(qint64 turnStartedMs READ turnStartedMs NOTIFY agentPhaseChanged)
    Q_PROPERTY(int currentStep READ currentStep NOTIFY agentPhaseChanged)
    Q_PROPERTY(QString currentToolTitle READ currentToolTitle NOTIFY agentPhaseChanged)
    Q_PROPERTY(QString provider READ provider NOTIFY configChanged)
    Q_PROPERTY(QString model READ model NOTIFY configChanged)
    Q_PROPERTY(QString apiFormat READ apiFormat NOTIFY configChanged)
    Q_PROPERTY(QString reasoningEffort READ reasoningEffort NOTIFY configChanged)
    Q_PROPERTY(int thinkingBudget READ thinkingBudget NOTIFY configChanged)
    Q_PROPERTY(QString baseUrl READ baseUrl NOTIFY configChanged)
    Q_PROPERTY(bool llmConfigured READ llmConfigured NOTIFY configChanged)
    Q_PROPERTY(QString llmConfigError READ llmConfigError NOTIFY configChanged)
    Q_PROPERTY(QString interlockMode READ interlockMode NOTIFY configChanged)
    Q_PROPERTY(QString sessionId READ sessionId NOTIFY sessionChanged)
    Q_PROPERTY(QString statusCard READ statusCard NOTIFY telemetryChanged)
    Q_PROPERTY(QString tokenUsageText READ tokenUsageText NOTIFY tokenUsageChanged)
    Q_PROPERTY(int pendingApprovalsCount READ pendingApprovalsCount NOTIFY pendingApprovalsChanged)
    Q_PROPERTY(QVariantMap currentApproval READ currentApproval NOTIFY pendingApprovalsChanged)
    Q_PROPERTY(QVariantMap target READ target NOTIFY telemetryChanged)
    Q_PROPERTY(QVariantMap probe READ probe NOTIFY telemetryChanged)
    Q_PROPERTY(QVariantMap rtt READ rtt NOTIFY telemetryChanged)
    Q_PROPERTY(QVariantMap uart READ uart NOTIFY telemetryChanged)
    Q_PROPERTY(QVariantMap rtos READ rtos NOTIFY telemetryChanged)
    Q_PROPERTY(bool flashing READ flashing NOTIFY probeFlashingChanged)
    Q_PROPERTY(bool building READ building NOTIFY buildStateChanged)
    Q_PROPERTY(bool footprintLoading READ footprintLoading NOTIFY footprintChanged)
    Q_PROPERTY(QVariantMap lastBuild READ lastBuild NOTIFY buildStateChanged)
    Q_PROPERTY(QVariantMap footprint READ footprint NOTIFY footprintChanged)
    Q_PROPERTY(bool elfUpdatedNotice READ elfUpdatedNotice NOTIFY elfUpdatedChanged)
    Q_PROPERTY(QString elfUpdatedPath READ elfUpdatedPath NOTIFY elfUpdatedChanged)
    Q_PROPERTY(bool crashLoading READ crashLoading NOTIFY crashReportChanged)
    Q_PROPERTY(QVariantMap crashReport READ crashReport NOTIFY crashReportChanged)
    Q_PROPERTY(bool svdLoading READ svdLoading NOTIFY svdDataChanged)
    Q_PROPERTY(QVariantMap svdPeripherals READ svdPeripherals NOTIFY svdDataChanged)
    Q_PROPERTY(QVariantMap svdRegisters READ svdRegisters NOTIFY svdDataChanged)
    Q_PROPERTY(bool doctorLoading READ doctorLoading NOTIFY doctorReportChanged)
    Q_PROPERTY(QVariantMap peripheralDiagnosis READ peripheralDiagnosis NOTIFY doctorReportChanged)
    Q_PROPERTY(QVariantList watchSuggestions READ watchSuggestions NOTIFY watchSuggestionsChanged)
    Q_PROPERTY(bool watchWriting READ watchWriting NOTIFY watchWritingChanged)
    Q_PROPERTY(QVariantList contextSuggestions READ contextSuggestions NOTIFY contextSuggestionsChanged)
    Q_PROPERTY(QVariantList workspaceChanges READ workspaceChanges NOTIFY workspaceChangesChanged)
    Q_PROPERTY(int workspaceChangesCount READ workspaceChangesCount NOTIFY workspaceChangesChanged)
    Q_PROPERTY(QVariantList discoveredProbes READ discoveredProbes NOTIFY discoveredProbesChanged)
    Q_PROPERTY(bool traceLoading READ traceLoading NOTIFY traceDataChanged)
    Q_PROPERTY(QVariantMap cycleReport READ cycleReport NOTIFY traceDataChanged)
    Q_PROPERTY(QVariantMap pcProfileReport READ pcProfileReport NOTIFY traceDataChanged)
    Q_PROPERTY(QVariantMap watchpointReport READ watchpointReport NOTIFY traceDataChanged)
    Q_PROPERTY(bool logicLoading READ logicLoading NOTIFY logicReportChanged)
    Q_PROPERTY(QVariantMap logicReport READ logicReport NOTIFY logicReportChanged)
    Q_PROPERTY(bool hilLoading READ hilLoading NOTIFY hilDataChanged)
    Q_PROPERTY(QVariantList hilSuites READ hilSuites NOTIFY hilDataChanged)
    Q_PROPERTY(QVariantMap hilReport READ hilReport NOTIFY hilDataChanged)

    Q_PROPERTY(QObject *messagesModel READ messagesModel CONSTANT)
    Q_PROPERTY(QObject *playbooksModel READ playbooksModel CONSTANT)
    Q_PROPERTY(QObject *sessionsModel READ sessionsModel CONSTANT)
    Q_PROPERTY(QObject *rttLogModel READ rttLogModel CONSTANT)
    Q_PROPERTY(QObject *uartLogModel READ uartLogModel CONSTANT)
    Q_PROPERTY(QObject *engineLogModel READ engineLogModel CONSTANT)
    Q_PROPERTY(QObject *watchModel READ watchModel CONSTANT)
    Q_PROPERTY(QObject *rtosTasksModel READ rtosTasksModel CONSTANT)
    Q_PROPERTY(QObject *rtosHazardsModel READ rtosHazardsModel CONSTANT)
    Q_PROPERTY(QObject *auditModel READ auditModel CONSTANT)

public:
    WorkbenchController(AppSettings *settings,
                        AppInfo *appInfo,
                        UpdateManager *updater,
                        DiagnosticsService *diagnostics,
                        bool demoMode = false,
                        QObject *parent = nullptr);
    ~WorkbenchController() override;

    void startEngine();
    void shutdownEngine();
    void setWindowMinimized(bool minimized);

    QString engineStatus() const { return m_engineStatus; }
    QString engineError() const { return m_engineError; }
    bool turnRunning() const { return m_turnRunning; }
    QString agentPhase() const { return m_agentPhase; }
    qint64 turnStartedMs() const { return m_turnStartedMs; }
    int currentStep() const { return m_currentStep; }
    QString currentToolTitle() const { return m_currentToolTitle; }
    QString provider() const { return m_provider; }
    QString model() const { return m_model; }
    QString apiFormat() const { return m_apiFormat; }
    QString reasoningEffort() const { return m_reasoningEffort; }
    int thinkingBudget() const { return m_thinkingBudget; }
    QString baseUrl() const { return m_baseUrl; }
    bool llmConfigured() const { return m_llmConfigured; }
    QString llmConfigError() const { return m_llmConfigError; }
    QString interlockMode() const { return m_interlockMode; }
    QString sessionId() const { return m_sessionId; }
    QString statusCard() const { return m_statusCard; }
    QString tokenUsageText() const { return m_tokenUsageText; }
    int pendingApprovalsCount() const { return m_pendingApprovals.size(); }
    QVariantMap currentApproval() const;
    QVariantMap target() const { return m_target; }
    QVariantMap probe() const { return m_probe; }
    QVariantMap rtt() const { return m_rtt; }
    QVariantMap uart() const { return m_uart; }
    QVariantMap rtos() const { return m_rtos; }
    bool flashing() const { return m_flashing; }
    bool building() const { return m_building; }
    bool footprintLoading() const { return m_footprintLoading; }
    QVariantMap lastBuild() const { return m_lastBuild; }
    QVariantMap footprint() const { return m_footprint; }
    bool elfUpdatedNotice() const { return m_elfUpdatedNotice; }
    QString elfUpdatedPath() const { return m_elfUpdatedPath; }
    bool crashLoading() const { return m_crashLoading; }
    QVariantMap crashReport() const { return m_crashReport; }
    bool svdLoading() const { return m_svdLoading; }
    QVariantMap svdPeripherals() const { return m_svdPeripherals; }
    QVariantMap svdRegisters() const { return m_svdRegisters; }
    bool doctorLoading() const { return m_doctorLoading; }
    QVariantMap peripheralDiagnosis() const { return m_peripheralDiagnosis; }
    QVariantList watchSuggestions() const { return m_watchSuggestions; }
    bool watchWriting() const { return m_watchWriting; }
    QVariantList contextSuggestions() const { return m_contextSuggestions; }
    QVariantList workspaceChanges() const { return m_workspaceChanges; }
    int workspaceChangesCount() const { return m_workspaceChanges.size(); }
    QVariantList discoveredProbes() const { return m_discoveredProbes; }
    bool traceLoading() const { return m_traceLoading; }
    QVariantMap cycleReport() const { return m_cycleReport; }
    QVariantMap pcProfileReport() const { return m_pcProfileReport; }
    QVariantMap watchpointReport() const { return m_watchpointReport; }
    bool logicLoading() const { return m_logicLoading; }
    QVariantMap logicReport() const { return m_logicReport; }
    bool hilLoading() const { return m_hilLoading; }
    QVariantList hilSuites() const { return m_hilSuites; }
    QVariantMap hilReport() const { return m_hilReport; }

    QObject *messagesModel() const;
    QObject *playbooksModel() const;
    QObject *sessionsModel() const;
    QObject *rttLogModel() const;
    QObject *uartLogModel() const;
    QObject *engineLogModel() const;
    QObject *watchModel() const;
    QObject *rtosTasksModel() const;
    QObject *rtosHazardsModel() const;
    QObject *auditModel() const;

    ConversationModel *conversation() const { return m_conversation; }
    PlaybookModel *playbooks() const { return m_playbooks; }
    SessionModel *sessions() const { return m_sessions; }
    LogModel *rttLogs() const { return m_rttLogs; }
    LogModel *uartLogs() const { return m_uartLogs; }
    LogModel *engineLogs() const { return m_engineLogs; }
    WatchModel *watch() const { return m_watch; }
    RtosTaskModel *rtosTasks() const { return m_rtosTasks; }
    RtosHazardModel *rtosHazards() const { return m_rtosHazards; }
    AuditModel *audit() const { return m_audit; }
    EngineClient *engineClient() const { return m_engine; }

    void setTargetMap(const QVariantMap &m);
    void setProbeMap(const QVariantMap &m);
    void setRttMap(const QVariantMap &m);
    void setUartMap(const QVariantMap &m);
    void setRtosMap(const QVariantMap &m);
    void setStatusCardText(const QString &md);
    void setTokenUsageText(const QString &text);
    void setEngineReadyDemo(const QString &provider,
                            const QString &model,
                            const QString &mode,
                            const QString &sessionId,
                            bool llmConfigured = true,
                            const QString &llmError = QString());
    void setAgentPhaseDemo(const QString &phase);
    void setBuildDemo(const QVariantMap &lastBuild,
                      const QVariantMap &footprint,
                      bool elfUpdated = false,
                      const QString &elfUpdatedPath = QString());
    void setDiagnoseDemo(const QVariantMap &crashReport,
                         const QVariantMap &svdPeripherals,
                         const QVariantMap &svdRegisters,
                         const QVariantMap &peripheralDiagnosis);
    void setWorkspaceChangesDemo(const QVariantList &changes);
    void setPhase6Demo(const QVariantList &discoveredProbes,
                       const QVariantMap &cycleReport,
                       const QVariantMap &pcProfileReport,
                       const QVariantMap &watchpointReport,
                       const QVariantMap &logicReport,
                       const QVariantList &hilSuites,
                       const QVariantMap &hilReport);

    Q_INVOKABLE void sendMessage(const QString &text, const QVariantList &attachments = QVariantList());
    Q_INVOKABLE void requestContextSuggestions(const QString &query);
    Q_INVOKABLE void clearContextSuggestions();
    Q_INVOKABLE void refreshWorkspaceChanges();
    Q_INVOKABLE void revertWorkspaceChange(const QString &relPath);
    Q_INVOKABLE void revertAllWorkspaceChanges();
    Q_INVOKABLE void compactConversation();
    Q_INVOKABLE void retryLastTurn();
    Q_INVOKABLE void abortTurn();
    Q_INVOKABLE void resolveApproval(const QString &requestId,
                                     bool approved,
                                     const QString &scope = QStringLiteral("once"),
                                     const QString &reason = QString());
    Q_INVOKABLE void setInterlockMode(const QString &mode);
    Q_INVOKABLE void openProject(const QString &pathOrUrl);
    Q_INVOKABLE void newSession();
    Q_INVOKABLE void loadSession(const QString &sessionId);
    Q_INVOKABLE void refreshSessions();
    Q_INVOKABLE void setSessionArchived(const QString &sessionId, bool archived);
    Q_INVOKABLE void setSessionPinned(const QString &sessionId, bool pinned);
    Q_INVOKABLE void setSessionTags(const QString &sessionId, const QStringList &tags);
    Q_INVOKABLE void renameSession(const QString &sessionId, const QString &title);
    Q_INVOKABLE void deleteSession(const QString &sessionId);
    Q_INVOKABLE void refreshSnapshot();
    Q_INVOKABLE void addWatch(const QString &expr);
    Q_INVOKABLE void removeWatch(const QString &expr);
    Q_INVOKABLE void clearWatch();
    Q_INVOKABLE void searchWatchSymbols(const QString &query);
    Q_INVOKABLE void clearWatchSuggestions();
    Q_INVOKABLE void writeWatchValue(const QString &expr, const QString &newValue);
    Q_INVOKABLE void probeConnect(const QString &backend = QString(),
                                  const QString &device = QString(),
                                  const QString &serialNo = QString());
    Q_INVOKABLE void discoverProbes();
    Q_INVOKABLE void runTraceMeasureCycles(double durationMs = 50.0, int coreHz = 0);
    Q_INVOKABLE void runTraceProfilePc(int samples = 100, double intervalMs = 1.0);
    Q_INVOKABLE void refreshTraceWatchpoints();
    Q_INVOKABLE void setTraceWatchpoint(const QString &target,
                                        const QString &access = QStringLiteral("write"),
                                        int sizeBytes = 0);
    Q_INVOKABLE void clearTraceWatchpoints(int slot = -1);
    Q_INVOKABLE void analyzeLogicCsv(const QString &pathOrUrl, double timeUnitS = 1.0);
    Q_INVOKABLE void decodeLogicSigrok(const QString &inputOrDriver,
                                       bool isDriver,
                                       const QString &protocol,
                                       const QString &channels = QString(),
                                       const QString &samplerate = QStringLiteral("4m"));
    Q_INVOKABLE void listHilSuites();
    Q_INVOKABLE void runHilSuite(const QString &specPath, bool confirmed = false);
    Q_INVOKABLE void probeDisconnect();
    Q_INVOKABLE void probeHalt();
    Q_INVOKABLE void probeResume();
    Q_INVOKABLE void probeReset(bool haltOnReset);
    Q_INVOKABLE void probeFlash(const QString &firmwarePath = QString(),
                                const QString &addressHex = QString(),
                                bool verify = true,
                                bool resetAfter = true,
                                bool runAfter = true,
                                const QString &backend = QString(),
                                const QString &device = QString());
    Q_INVOKABLE void runBuild(bool clean = false,
                              bool flashAfter = false,
                              const QString &target = QString());
    Q_INVOKABLE void refreshFootprint();
    Q_INVOKABLE void dismissElfNotice();
    Q_INVOKABLE void runCrashDiagnosis(bool keepHalted = false);
    Q_INVOKABLE void loadSvdPeripherals();
    Q_INVOKABLE void readSvdPeripheral(const QString &peripheralName);
    Q_INVOKABLE void runPeripheralDoctor(const QString &peripheralName);
    Q_INVOKABLE void rttStart(int channel = 0);
    Q_INVOKABLE void rttStop();
    Q_INVOKABLE void rttWrite(const QString &text, bool hexMode = false, bool appendCrlf = false);
    Q_INVOKABLE void uartStart(const QString &port, int baudrate = 115200);
    Q_INVOKABLE void uartStop();
    Q_INVOKABLE void uartWrite(const QString &text, bool hexMode = false, bool appendCrlf = false);
    Q_INVOKABLE void clearRttLogs();
    Q_INVOKABLE void clearUartLogs();
    Q_INVOKABLE void clearEngineLogs();
    Q_INVOKABLE void restartEngine();
    Q_INVOKABLE void applyModelConfig(const QString &provider,
                                      const QString &model,
                                      const QString &baseUrl,
                                      const QString &apiKey,
                                      bool saveUserConfig = false,
                                      const QString &apiFormat = QStringLiteral("openai"),
                                      const QString &extraHeaders = QString(),
                                      const QString &reasoningEffort = QString(),
                                      int thinkingBudget = -1);
    Q_INVOKABLE void setReasoningEffort(const QString &effort, int thinkingBudget = -1);
    Q_INVOKABLE void testModelConnection(const QString &provider,
                                         const QString &model,
                                         const QString &baseUrl,
                                         const QString &apiKey,
                                         const QString &apiFormat = QStringLiteral("openai"),
                                         const QString &extraHeaders = QString());
    Q_INVOKABLE void fetchProviderModels(const QString &provider,
                                         const QString &baseUrl,
                                         const QString &apiKey,
                                         const QString &apiFormat = QStringLiteral("openai"),
                                         const QString &extraHeaders = QString());
    Q_INVOKABLE void signInAccount(const QString &email,
                                   const QString &gatewayUrl,
                                   const QString &accessToken,
                                   const QString &model = QString(),
                                   const QString &apiFormat = QStringLiteral("openai"));
    Q_INVOKABLE void signOutAccount();
    Q_INVOKABLE void seedDemoState(const QString &state);

signals:
    void engineStatusChanged();
    void turnRunningChanged();
    void agentPhaseChanged();
    void configChanged();
    void modelConfigApplied(bool ok, const QString &error);
    void aiSetupRequired(const QString &reason);
    void sessionChanged();
    void telemetryChanged();
    void probeActionFinished(const QString &action, bool ok, const QString &message);
    void probeFlashingChanged();
    void buildStateChanged();
    void buildFinished(bool ok, const QString &summary);
    void footprintChanged();
    void elfUpdatedChanged();
    void elfArtifactUpdated(const QString &elfPath);
    void crashReportChanged();
    void svdDataChanged();
    void doctorReportChanged();
    void diagnoseFinished(const QString &action, bool ok, const QString &summary);
    void watchSuggestionsChanged();
    void watchWritingChanged();
    void watchWriteFinished(const QString &expr, bool ok, const QString &message);
    void contextSuggestionsChanged();
    void workspaceChangesChanged();
    void workspaceChangeReverted(const QString &path, bool ok, const QString &message);
    void conversationCompacted(bool compacted, int previousCount, int messageCount);
    void discoveredProbesChanged();
    void traceDataChanged();
    void traceActionFinished(const QString &action, bool ok, const QString &message);
    void logicReportChanged();
    void logicActionFinished(bool ok, const QString &message);
    void hilDataChanged();
    void hilActionFinished(bool ok, const QString &message);
    void tokenUsageChanged();
    void pendingApprovalsChanged();

private slots:
    void onEngineStarted();
    void onEngineReady(const QJsonObject &data);
    void onEngineEvent(const QString &kind, quint64 seq, double timestamp, const QJsonObject &data);
    void onEngineStderr(const QString &line);
    void onEngineExited(int exitCode, const QString &reason);
    void onEngineError(const QString &error);
    void onPollTimerTick();

private:
    struct ApprovalItem {
        QString requestId;
        QString toolName;
        QString riskLevel;
        QString summary;
        QString detailsJson;
        QString diffPreview;
        QString svdPreview;
        bool isHardwareDanger = false;
    };

    void applyTelemetrySnapshot(const QJsonObject &snap);
    void pollLogsIncremental(const QString &source);
    void updatePollingRate();
    void syncElfWatcher(const QString &elfPath);
    void refreshElfBaseline(const QString &elfPath);
    void checkElfWatchedChange();
    void enqueueApproval(const QJsonObject &reqObj);
    void removeApprovalById(const QString &reqId);
    void setEngineStatus(const QString &status, const QString &error = QString());

    AppSettings *m_settings = nullptr;
    AppInfo *m_appInfo = nullptr;
    UpdateManager *m_updater = nullptr;
    DiagnosticsService *m_diagnostics = nullptr;
    bool m_demoMode = false;
    bool m_demoSeeded = false;

    EngineClient *m_engine = nullptr;
    ConversationModel *m_conversation = nullptr;
    PlaybookModel *m_playbooks = nullptr;
    SessionModel *m_sessions = nullptr;
    LogModel *m_rttLogs = nullptr;
    LogModel *m_uartLogs = nullptr;
    LogModel *m_engineLogs = nullptr;
    WatchModel *m_watch = nullptr;
    RtosTaskModel *m_rtosTasks = nullptr;
    RtosHazardModel *m_rtosHazards = nullptr;
    AuditModel *m_audit = nullptr;

    QTimer *m_pollTimer = nullptr;
    QFileSystemWatcher *m_elfWatcher = nullptr;
    QTimer *m_elfDebounce = nullptr;
    bool m_telemetryInFlight = false;
    bool m_rttLogsInFlight = false;
    bool m_uartLogsInFlight = false;
    bool m_flashing = false;
    bool m_building = false;
    bool m_footprintLoading = false;
    bool m_elfUpdatedNotice = false;
    bool m_crashLoading = false;
    bool m_svdLoading = false;
    bool m_doctorLoading = false;
    bool m_watchWriting = false;
    bool m_traceLoading = false;
    bool m_logicLoading = false;
    bool m_hilLoading = false;
    bool m_windowMinimized = false;

    QString m_watchedElfPath;
    QString m_elfUpdatedPath;
    qint64 m_lastKnownElfMtimeMs = -1;
    qint64 m_lastKnownElfSize = -1;

    QString m_engineStatus = QStringLiteral("stopped");
    QString m_engineError;
    bool m_turnRunning = false;
    QString m_agentPhase = QStringLiteral("idle");
    qint64 m_turnStartedMs = 0;
    int m_currentStep = 0;
    QString m_currentToolTitle;
    QString m_lastUserText;
    QVariantList m_lastUserAttachments;
    QString m_provider;
    QString m_model;
    QString m_apiFormat = QStringLiteral("openai");
    QString m_reasoningEffort = QStringLiteral("auto");
    int m_thinkingBudget = 0;
    QString m_baseUrl;
    bool m_llmConfigured = false;
    QString m_llmConfigError;
    QString m_interlockMode = QStringLiteral("interactive");
    QString m_sessionId;
    QString m_statusCard;
    QString m_tokenUsageText;
    QStringList m_watchExprs;
    QList<ApprovalItem> m_pendingApprovals;

    QVariantMap m_target;
    QVariantMap m_probe;
    QVariantMap m_rtt;
    QVariantMap m_uart;
    QVariantMap m_rtos;
    QVariantMap m_lastBuild;
    QVariantMap m_footprint;
    QVariantMap m_crashReport;
    QVariantMap m_svdPeripherals;
    QVariantMap m_svdRegisters;
    QVariantMap m_peripheralDiagnosis;
    QVariantList m_watchSuggestions;
    QVariantList m_contextSuggestions;
    QVariantList m_workspaceChanges;
    QVariantList m_discoveredProbes;
    QVariantMap m_cycleReport;
    QVariantMap m_pcProfileReport;
    QVariantMap m_watchpointReport;
    QVariantMap m_logicReport;
    QVariantList m_hilSuites;
    QVariantMap m_hilReport;
};
