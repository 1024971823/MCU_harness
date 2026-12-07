#include "controllers/WorkbenchController.h"
#include "app/AppInfo.h"
#include "backend/EngineClient.h"
#include "controllers/DemoSeeder.h"
#include "core/AppSettings.h"
#include "core/DiagnosticsService.h"
#include "core/UpdateManager.h"
#include "models/AuditModel.h"
#include "models/ConversationModel.h"
#include "models/LogModel.h"
#include "models/PlaybookModel.h"
#include "models/RtosTaskModel.h"
#include "models/SessionModel.h"
#include "models/WatchModel.h"

#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QFileSystemWatcher>
#include <QJsonArray>
#include <QJsonDocument>
#include <QTimer>
#include <QUrl>

namespace {

QList<LogModel::Entry> parseLogEntriesArray(const QJsonArray &arr) {
    QList<LogModel::Entry> out;
    out.reserve(arr.size());
    for (const QJsonValue &v : arr) {
        const QJsonObject obj = v.toObject();
        LogModel::Entry e;
        e.seq = static_cast<quint64>(obj.value(QStringLiteral("seq")).toInteger(0));
        e.timestamp = obj.value(QStringLiteral("timestamp")).toDouble(0.0);
        e.text = obj.value(QStringLiteral("text")).toString();
        e.rawHex = obj.value(QStringLiteral("raw_hex")).toString();
        out.append(std::move(e));
    }
    return out;
}

bool isLocalSlashCommand(const QString &trimmed) {
    if (!trimmed.startsWith(QLatin1Char('/'))) {
        return false;
    }
    const int spaceIdx = trimmed.indexOf(QLatin1Char(' '));
    const QString cmd = (spaceIdx > 0 ? trimmed.left(spaceIdx) : trimmed).toLower();
    return cmd == QStringLiteral("/status") ||
           cmd == QStringLiteral("/help") ||
           cmd == QStringLiteral("/clear") ||
           cmd == QStringLiteral("/compact") ||
           cmd == QStringLiteral("/audit") ||
           cmd == QStringLiteral("/mode") ||
           cmd == QStringLiteral("/history") ||
           cmd == QStringLiteral("/sessions");
}

QVariantList parseChangesArray(const QJsonArray &arr) {
    QVariantList out;
    out.reserve(arr.size());
    for (const QJsonValue &v : arr) {
        const QJsonObject obj = v.toObject();
        QVariantMap item;
        item.insert(QStringLiteral("path"), obj.value(QStringLiteral("path")).toString());
        item.insert(QStringLiteral("status"), obj.value(QStringLiteral("status")).toString(QStringLiteral("modified")));
        item.insert(QStringLiteral("addedLines"), obj.value(QStringLiteral("added_lines")).toInt(0));
        item.insert(QStringLiteral("removedLines"), obj.value(QStringLiteral("removed_lines")).toInt(0));
        item.insert(QStringLiteral("editCount"), obj.value(QStringLiteral("edit_count")).toInt(1));
        item.insert(QStringLiteral("lastModifiedAt"), obj.value(QStringLiteral("last_modified_at")).toDouble(0.0));
        item.insert(QStringLiteral("diff"), obj.value(QStringLiteral("diff")).toString());
        out.append(item);
    }
    return out;
}

QString normalizeApiFormat(const QString &value) {
    const QString fmt = value.trimmed().toLower();
    if (fmt == QStringLiteral("openai_responses") ||
        fmt == QStringLiteral("responses") ||
        fmt == QStringLiteral("openai-responses")) {
        return QStringLiteral("openai_responses");
    }
    if (fmt == QStringLiteral("anthropic")) {
        return QStringLiteral("anthropic");
    }
    if (fmt == QStringLiteral("gemini")) {
        return QStringLiteral("gemini");
    }
    return QStringLiteral("openai");
}

} // namespace

WorkbenchController::WorkbenchController(AppSettings *settings,
                                         AppInfo *appInfo,
                                         UpdateManager *updater,
                                         DiagnosticsService *diagnostics,
                                         bool demoMode,
                                         QObject *parent)
    : QObject(parent)
    , m_settings(settings)
    , m_appInfo(appInfo)
    , m_updater(updater)
    , m_diagnostics(diagnostics)
    , m_demoMode(demoMode)
    , m_engine(new EngineClient(this))
    , m_conversation(new ConversationModel(this))
    , m_playbooks(new PlaybookModel(this))
    , m_sessions(new SessionModel(this))
    , m_rttLogs(new LogModel(20000, this))
    , m_uartLogs(new LogModel(20000, this))
    , m_engineLogs(new LogModel(20000, this))
    , m_watch(new WatchModel(this))
    , m_rtosTasks(new RtosTaskModel(this))
    , m_rtosHazards(new RtosHazardModel(this))
    , m_audit(new AuditModel(this))
    , m_pollTimer(new QTimer(this))
    , m_elfWatcher(new QFileSystemWatcher(this))
    , m_elfDebounce(new QTimer(this)) {
    if (m_diagnostics) {
        m_diagnostics->setEngineClient(m_engine);
    }

    if (m_settings) {
        m_provider = m_settings->provider();
        m_model = m_settings->model();
        m_apiFormat = m_settings->apiFormat();
        m_reasoningEffort = m_settings->reasoningEffort();
        m_thinkingBudget = m_settings->thinkingBudget();
        m_baseUrl = m_settings->baseUrl();
        m_interlockMode = m_settings->interlockMode();
        m_watchExprs = m_settings->watchExpressions();

        QVariantMap t;
        t.insert(QStringLiteral("projectDir"), m_settings->projectDir());
        m_target = t;

        connect(m_settings, &AppSettings::telemetryIntervalMsChanged, this, &WorkbenchController::updatePollingRate);
        connect(m_settings, &AppSettings::autoRefreshChanged, this, &WorkbenchController::updatePollingRate);
        connect(m_settings, &AppSettings::languageChanged, this, [this]() {
            m_playbooks->refreshLocalization();
            m_sessions->refreshLocalization();
        });
    }

    connect(m_engine, &EngineClient::started, this, &WorkbenchController::onEngineStarted);
    connect(m_engine, &EngineClient::readyReceived, this, &WorkbenchController::onEngineReady);
    connect(m_engine, &EngineClient::eventReceived, this, &WorkbenchController::onEngineEvent);
    connect(m_engine, &EngineClient::stderrLine, this, &WorkbenchController::onEngineStderr);
    connect(m_engine, &EngineClient::exited, this, &WorkbenchController::onEngineExited);
    connect(m_engine, &EngineClient::errorOccurred, this, &WorkbenchController::onEngineError);

    connect(m_pollTimer, &QTimer::timeout, this, &WorkbenchController::onPollTimerTick);

    m_elfDebounce->setSingleShot(true);
    m_elfDebounce->setInterval(400);
    connect(m_elfDebounce, &QTimer::timeout, this, &WorkbenchController::checkElfWatchedChange);
    connect(m_elfWatcher, &QFileSystemWatcher::fileChanged, this, [this](const QString &) {
        if (!m_demoMode) {
            m_elfDebounce->start();
        }
    });
    connect(m_elfWatcher, &QFileSystemWatcher::directoryChanged, this, [this](const QString &) {
        if (!m_demoMode && !m_watchedElfPath.isEmpty()) {
            m_elfDebounce->start();
        }
    });

    updatePollingRate();
}

WorkbenchController::~WorkbenchController() {
    shutdownEngine();
}

QObject *WorkbenchController::messagesModel() const { return m_conversation; }
QObject *WorkbenchController::playbooksModel() const { return m_playbooks; }
QObject *WorkbenchController::sessionsModel() const { return m_sessions; }
QObject *WorkbenchController::rttLogModel() const { return m_rttLogs; }
QObject *WorkbenchController::uartLogModel() const { return m_uartLogs; }
QObject *WorkbenchController::engineLogModel() const { return m_engineLogs; }
QObject *WorkbenchController::watchModel() const { return m_watch; }
QObject *WorkbenchController::rtosTasksModel() const { return m_rtosTasks; }
QObject *WorkbenchController::rtosHazardsModel() const { return m_rtosHazards; }
QObject *WorkbenchController::auditModel() const { return m_audit; }

void WorkbenchController::setTargetMap(const QVariantMap &m) {
    m_target = m;
    emit telemetryChanged();
}

void WorkbenchController::setProbeMap(const QVariantMap &m) {
    m_probe = m;
    emit telemetryChanged();
}

void WorkbenchController::setRttMap(const QVariantMap &m) {
    m_rtt = m;
    emit telemetryChanged();
}

void WorkbenchController::setUartMap(const QVariantMap &m) {
    m_uart = m;
    emit telemetryChanged();
}

void WorkbenchController::setRtosMap(const QVariantMap &m) {
    m_rtos = m;
    emit telemetryChanged();
}

void WorkbenchController::setStatusCardText(const QString &md) {
    m_statusCard = md;
    emit telemetryChanged();
}

void WorkbenchController::setTokenUsageText(const QString &text) {
    if (m_tokenUsageText != text) {
        m_tokenUsageText = text;
        emit tokenUsageChanged();
    }
}

void WorkbenchController::setEngineReadyDemo(const QString &provider,
                                             const QString &model,
                                             const QString &mode,
                                             const QString &sessionId,
                                             bool llmConfigured,
                                             const QString &llmError) {
    m_provider = provider;
    m_model = model;
    m_interlockMode = mode;
    m_sessionId = sessionId;
    m_llmConfigured = llmConfigured;
    m_llmConfigError = llmError;
    setEngineStatus(QStringLiteral("ready"));
    emit configChanged();
    emit sessionChanged();
}

void WorkbenchController::setAgentPhaseDemo(const QString &phase) {
    const QString nextPhase = phase.isEmpty() ? QStringLiteral("idle") : phase;
    const bool running = (nextPhase != QStringLiteral("idle"));
    const bool runningChanged = (m_turnRunning != running);

    m_agentPhase = nextPhase;
    m_turnRunning = running;
    if (running) {
        m_turnStartedMs = QDateTime::currentMSecsSinceEpoch() - 6400;
        if (m_currentStep == 0) {
            m_currentStep = 2;
        }
    } else {
        m_turnStartedMs = 0;
        m_currentStep = 0;
        m_currentToolTitle.clear();
    }

    emit agentPhaseChanged();
    if (runningChanged) {
        emit turnRunningChanged();
    }
}

void WorkbenchController::setBuildDemo(const QVariantMap &lastBuild,
                                       const QVariantMap &footprint,
                                       bool elfUpdated,
                                       const QString &elfUpdatedPath) {
    m_lastBuild = lastBuild;
    m_footprint = footprint;
    m_elfUpdatedNotice = elfUpdated;
    m_elfUpdatedPath = elfUpdatedPath;
    emit buildStateChanged();
    emit footprintChanged();
    emit elfUpdatedChanged();
}

void WorkbenchController::setDiagnoseDemo(const QVariantMap &crashReport,
                                          const QVariantMap &svdPeripherals,
                                          const QVariantMap &svdRegisters,
                                          const QVariantMap &peripheralDiagnosis) {
    m_crashReport = crashReport;
    m_svdPeripherals = svdPeripherals;
    m_svdRegisters = svdRegisters;
    m_peripheralDiagnosis = peripheralDiagnosis;
    emit crashReportChanged();
    emit svdDataChanged();
    emit doctorReportChanged();
}

void WorkbenchController::setWorkspaceChangesDemo(const QVariantList &changes) {
    m_workspaceChanges = changes;
    emit workspaceChangesChanged();
}

void WorkbenchController::setPhase6Demo(const QVariantList &discoveredProbes,
                                        const QVariantMap &cycleReport,
                                        const QVariantMap &pcProfileReport,
                                        const QVariantMap &watchpointReport,
                                        const QVariantMap &logicReport,
                                        const QVariantList &hilSuites,
                                        const QVariantMap &hilReport) {
    m_discoveredProbes = discoveredProbes;
    m_cycleReport = cycleReport;
    m_pcProfileReport = pcProfileReport;
    m_watchpointReport = watchpointReport;
    m_logicReport = logicReport;
    m_hilSuites = hilSuites;
    m_hilReport = hilReport;
    emit discoveredProbesChanged();
    emit traceDataChanged();
    emit logicReportChanged();
    emit hilDataChanged();
}

void WorkbenchController::setEngineStatus(const QString &status, const QString &error) {
    if (m_engineStatus != status || m_engineError != error) {
        m_engineStatus = status;
        m_engineError = error;
        emit engineStatusChanged();
    }
}

void WorkbenchController::startEngine() {
    EngineClient::LaunchConfig cfg;
    if (m_settings) {
        cfg.projectDir = m_settings->projectDir().isEmpty() ? QDir::currentPath() : m_settings->projectDir();
        cfg.provider = m_settings->provider();
        cfg.model = m_settings->model();
        cfg.baseUrl = m_settings->baseUrl();
        cfg.apiFormat = m_settings->apiFormat();
        cfg.reasoningEffort = m_settings->reasoningEffort();
        cfg.thinkingBudget = m_settings->thinkingBudget();
        cfg.extraHeaders = m_settings->extraHeaders();
        cfg.apiKey = m_settings->apiKey();
        cfg.mode = m_settings->interlockMode();
        cfg.mockLlm = m_settings->mockLlm() || m_demoMode;
    } else {
        cfg.projectDir = QDir::currentPath();
        cfg.mockLlm = m_demoMode;
    }

    setEngineStatus(QStringLiteral("starting"));
    m_engine->start(cfg);
}

void WorkbenchController::shutdownEngine() {
    m_pollTimer->stop();
    m_engine->shutdown();
    setEngineStatus(QStringLiteral("stopped"));
}

void WorkbenchController::restartEngine() {
    m_demoSeeded = false;
    setEngineStatus(QStringLiteral("starting"));
    m_engine->restart();
}

void WorkbenchController::setWindowMinimized(bool minimized) {
    if (m_windowMinimized != minimized) {
        m_windowMinimized = minimized;
        updatePollingRate();
    }
}

void WorkbenchController::updatePollingRate() {
    if (m_settings && !m_settings->autoRefresh()) {
        m_pollTimer->stop();
        return;
    }
    const int baseMs = m_settings ? m_settings->telemetryIntervalMs() : 1000;
    const int interval = (m_windowMinimized || m_turnRunning) ? qMax(baseMs, 5000) : baseMs;
    m_pollTimer->setInterval(interval);
    if (m_engine->isRunning() && !m_pollTimer->isActive()) {
        m_pollTimer->start();
    }
}

QVariantMap WorkbenchController::currentApproval() const {
    if (m_pendingApprovals.isEmpty()) {
        return {};
    }
    const ApprovalItem &item = m_pendingApprovals.first();
    QVariantMap m;
    m.insert(QStringLiteral("requestId"), item.requestId);
    m.insert(QStringLiteral("toolName"), item.toolName);
    m.insert(QStringLiteral("riskLevel"), item.riskLevel);
    m.insert(QStringLiteral("summary"), item.summary);
    m.insert(QStringLiteral("detailsJson"), item.detailsJson);
    m.insert(QStringLiteral("diffPreview"), item.diffPreview);
    m.insert(QStringLiteral("svdPreview"), item.svdPreview);
    m.insert(QStringLiteral("isHardwareDanger"), item.isHardwareDanger);
    return m;
}

void WorkbenchController::enqueueApproval(const QJsonObject &reqObj) {
    const QString reqId = reqObj.value(QStringLiteral("request_id")).toString();
    if (reqId.isEmpty()) {
        return;
    }
    for (const ApprovalItem &existing : m_pendingApprovals) {
        if (existing.requestId == reqId) {
            return;
        }
    }

    ApprovalItem item;
    item.requestId = reqId;
    item.toolName = reqObj.value(QStringLiteral("tool_name")).toString();
    item.riskLevel = reqObj.value(QStringLiteral("risk_level")).toString(QStringLiteral("hardware_state"));
    item.summary = reqObj.value(QStringLiteral("summary")).toString();
    item.detailsJson = QString::fromUtf8(
        QJsonDocument(reqObj.value(QStringLiteral("details")).toObject()).toJson(QJsonDocument::Indented));
    item.diffPreview = reqObj.value(QStringLiteral("diff_preview")).toString();
    item.svdPreview = reqObj.value(QStringLiteral("svd_preview")).toString();
    item.isHardwareDanger = (item.riskLevel == QStringLiteral("hardware_danger") ||
                             item.toolName == QStringLiteral("flash_firmware") ||
                             item.toolName == QStringLiteral("write_memory") ||
                             item.toolName == QStringLiteral("run_hil_tests"));

    m_pendingApprovals.append(std::move(item));
    emit pendingApprovalsChanged();
}

void WorkbenchController::removeApprovalById(const QString &reqId) {
    for (int i = 0; i < m_pendingApprovals.size(); ++i) {
        if (m_pendingApprovals.at(i).requestId == reqId) {
            m_pendingApprovals.removeAt(i);
            emit pendingApprovalsChanged();
            return;
        }
    }
}

void WorkbenchController::onEngineStarted() {
    m_engineLogs->appendEntry(0, 0.0, QStringLiteral("[studio] Python RPC engine started."), QStringLiteral("info"));
}

void WorkbenchController::onEngineReady(const QJsonObject &data) {
    m_sessionId = data.value(QStringLiteral("session_id")).toString();
    m_provider = data.value(QStringLiteral("provider")).toString();
    m_model = data.value(QStringLiteral("model")).toString();
    m_apiFormat = data.value(QStringLiteral("api_format")).toString(QStringLiteral("openai"));
    m_reasoningEffort = AppSettings::normalizeReasoningEffort(
        data.value(QStringLiteral("reasoning_effort")).toString(m_reasoningEffort));
    m_thinkingBudget = qBound(0, data.value(QStringLiteral("thinking_budget")).toInt(m_thinkingBudget), 65536);
    m_baseUrl = data.value(QStringLiteral("base_url")).toString();
    m_llmConfigured = data.value(QStringLiteral("llm_configured")).toBool(true);
    m_llmConfigError = data.value(QStringLiteral("llm_error")).toString();
    m_interlockMode = data.value(QStringLiteral("interlock_mode")).toString(QStringLiteral("interactive"));

    setEngineStatus(QStringLiteral("ready"));
    emit configChanged();
    emit sessionChanged();

    m_engine->sendRequest(QStringLiteral("ping"), QJsonObject(), [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok && m_appInfo && res.contains(QStringLiteral("version"))) {
            m_appInfo->setEngineVersion(res.value(QStringLiteral("version")).toString());
        }
    });

    m_engine->sendRequest(QStringLiteral("playbooks"), QJsonObject(), [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok) {
            m_playbooks->updatePlaybooks(res.value(QStringLiteral("playbooks")).toArray());
        }
    });

    refreshSessions();
    if (!m_demoSeeded) {
        refreshSnapshot();
        refreshWorkspaceChanges();
        discoverProbes();
        listHilSuites();
    }
    updatePollingRate();
}

void WorkbenchController::onEngineEvent(const QString &kind, quint64 seq, double timestamp, const QJsonObject &data) {
    Q_UNUSED(seq);
    Q_UNUSED(timestamp);

    if (kind == QStringLiteral("turn_started")) {
        if (!m_turnRunning) {
            m_turnRunning = true;
            emit turnRunningChanged();
            updatePollingRate();
        }
        m_agentPhase = QStringLiteral("waiting");
        m_turnStartedMs = QDateTime::currentMSecsSinceEpoch();
        m_currentStep = 0;
        m_currentToolTitle.clear();
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("llm_request")) {
        m_currentStep = data.value(QStringLiteral("step")).toInt(m_currentStep);
        if (m_agentPhase != QStringLiteral("approval")) {
            m_agentPhase = QStringLiteral("waiting");
        }
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("reasoning_delta")) {
        m_conversation->appendReasoningDelta(data.value(QStringLiteral("delta")).toString());
        m_agentPhase = QStringLiteral("thinking");
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("text_delta")) {
        m_conversation->appendAssistantDelta(data.value(QStringLiteral("delta")).toString());
        m_agentPhase = QStringLiteral("responding");
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("tool_call")) {
        const QString name = data.value(QStringLiteral("name")).toString();
        m_conversation->addToolCall(
            data.value(QStringLiteral("id")).toString(),
            name,
            data.value(QStringLiteral("arguments")).toObject());
        m_agentPhase = QStringLiteral("tool");
        m_currentToolTitle = ConversationModel::toolTitle(name);
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("tool_result")) {
        m_conversation->upsertToolResult(
            data.value(QStringLiteral("id")).toString(),
            data.value(QStringLiteral("name")).toString(),
            data.value(QStringLiteral("ok")).toBool(false),
            data.value(QStringLiteral("denied")).toBool(false),
            data.value(QStringLiteral("hard_denied")).toBool(false),
            data.value(QStringLiteral("result")).toObject(),
            data.value(QStringLiteral("error")).toString());
        m_agentPhase = QStringLiteral("waiting");
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("approval_required")) {
        enqueueApproval(data);
        m_agentPhase = QStringLiteral("approval");
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("approval_resolved")) {
        removeApprovalById(data.value(QStringLiteral("request_id")).toString());
        m_agentPhase = QStringLiteral("tool");
        emit agentPhaseChanged();
    } else if (kind == QStringLiteral("turn_completed")) {
        m_conversation->finishReasoning();
        m_conversation->finishAssistantMessage(data.value(QStringLiteral("text")).toString());
        m_agentPhase = QStringLiteral("idle");
        m_currentToolTitle.clear();
        emit agentPhaseChanged();
        if (m_turnRunning) {
            m_turnRunning = false;
            emit turnRunningChanged();
            updatePollingRate();
        }
        const QJsonObject usage = data.value(QStringLiteral("usage")).toObject();
        const int totalTok = usage.value(QStringLiteral("total_tokens")).toInt(0);
        const int promptTok = usage.value(QStringLiteral("prompt_tokens")).toInt(0);
        const int compTok = usage.value(QStringLiteral("completion_tokens")).toInt(0);
        if (totalTok > 0) {
            setTokenUsageText(QStringLiteral("tokens: %1 (%2 in / %3 out)").arg(totalTok).arg(promptTok).arg(compTok));
        }
        const QString err = data.value(QStringLiteral("error")).toString();
        if (!err.isEmpty()) {
            m_conversation->addNotice(QStringLiteral("error"), err);
        }
        refreshSnapshot();
        refreshSessions();
    } else if (kind == QStringLiteral("turn_error")) {
        m_conversation->finishReasoning();
        m_conversation->finishAssistantMessage();
        m_conversation->addNotice(QStringLiteral("error"), data.value(QStringLiteral("error")).toString());
        m_agentPhase = QStringLiteral("idle");
        m_currentToolTitle.clear();
        emit agentPhaseChanged();
        if (m_turnRunning) {
            m_turnRunning = false;
            emit turnRunningChanged();
            updatePollingRate();
        }
    } else if (kind == QStringLiteral("workspace_changes_updated")) {
        if (!m_demoSeeded) {
            refreshWorkspaceChanges();
        }
    }
}

void WorkbenchController::onEngineStderr(const QString &line) {
    m_engineLogs->appendEntry(0, 0.0, line);
}

void WorkbenchController::onEngineExited(int exitCode, const QString &reason) {
    Q_UNUSED(exitCode);
    m_conversation->finishReasoning();
    m_conversation->finishAssistantMessage();
    m_agentPhase = QStringLiteral("idle");
    m_currentToolTitle.clear();
    emit agentPhaseChanged();
    if (m_turnRunning) {
        m_turnRunning = false;
        emit turnRunningChanged();
    }
    m_pollTimer->stop();
    setEngineStatus(QStringLiteral("error"), reason);
    m_engineLogs->appendEntry(0, 0.0, reason, QStringLiteral("error"));
}

void WorkbenchController::onEngineError(const QString &error) {
    setEngineStatus(QStringLiteral("error"), error);
    m_engineLogs->appendEntry(0, 0.0, error, QStringLiteral("error"));
}

void WorkbenchController::onPollTimerTick() {
    if (!m_engine->isRunning() || m_demoSeeded) {
        return;
    }
    refreshSnapshot();
    pollLogsIncremental(QStringLiteral("rtt"));
    pollLogsIncremental(QStringLiteral("uart"));
}

void WorkbenchController::refreshSnapshot() {
    if (!m_engine->isRunning() || m_telemetryInFlight) {
        return;
    }
    m_telemetryInFlight = true;
    QJsonObject params;
    params.insert(QStringLiteral("watch_exprs"), QJsonArray::fromStringList(m_watchExprs));

    m_engine->sendRequest(
        QStringLiteral("telemetry"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &) {
            m_telemetryInFlight = false;
            if (ok) {
                applyTelemetrySnapshot(res);
            }
        },
        8000);
}

void WorkbenchController::pollLogsIncremental(const QString &source) {
    if (!m_engine->isRunning()) {
        return;
    }
    const bool isRtt = (source == QStringLiteral("rtt"));
    if (isRtt && m_rttLogsInFlight) {
        return;
    }
    if (!isRtt && m_uartLogsInFlight) {
        return;
    }
    if (isRtt) {
        m_rttLogsInFlight = true;
    } else {
        m_uartLogsInFlight = true;
    }

    const quint64 afterSeq = isRtt ? m_rttLogs->lastSeq() : m_uartLogs->lastSeq();
    QJsonObject params;
    params.insert(QStringLiteral("source"), source);
    params.insert(QStringLiteral("after_seq"), static_cast<qint64>(afterSeq));
    params.insert(QStringLiteral("limit"), 2000);

    m_engine->sendRequest(
        QStringLiteral("logs_since"),
        params,
        [this, isRtt](bool ok, const QJsonObject &res, const QString &) {
            if (isRtt) {
                m_rttLogsInFlight = false;
            } else {
                m_uartLogsInFlight = false;
            }
            if (!ok) {
                return;
            }
            const QList<LogModel::Entry> entries = parseLogEntriesArray(res.value(QStringLiteral("entries")).toArray());
            if (!entries.isEmpty()) {
                if (isRtt) {
                    m_rttLogs->appendEntries(entries);
                } else {
                    m_uartLogs->appendEntries(entries);
                }
            }
        },
        5000);
}

void WorkbenchController::applyTelemetrySnapshot(const QJsonObject &snap) {
    if (snap.isEmpty()) {
        return;
    }

    const QString newSession = snap.value(QStringLiteral("session_id")).toString();
    if (!newSession.isEmpty() && newSession != m_sessionId) {
        m_sessionId = newSession;
        m_sessions->setCurrentSessionId(m_sessionId);
        emit sessionChanged();
    }

    const QString newProv = snap.value(QStringLiteral("provider")).toString();
    const QString newModel = snap.value(QStringLiteral("model")).toString();
    const QString newFmt = snap.value(QStringLiteral("api_format")).toString();
    const QString rawEffort = snap.contains(QStringLiteral("reasoning_effort"))
        ? AppSettings::normalizeReasoningEffort(snap.value(QStringLiteral("reasoning_effort")).toString())
        : QString();
    const bool hasBudget = snap.contains(QStringLiteral("thinking_budget"));
    const int newBudget = hasBudget
        ? qBound(0, snap.value(QStringLiteral("thinking_budget")).toInt(m_thinkingBudget), 65536)
        : m_thinkingBudget;
    const QString newUrl = snap.value(QStringLiteral("base_url")).toString();
    const QString newMode = snap.value(QStringLiteral("interlock_mode")).toString();
    const bool hasLlmFlag = snap.contains(QStringLiteral("llm_configured"));
    const bool newLlmConfigured = hasLlmFlag ? snap.value(QStringLiteral("llm_configured")).toBool(m_llmConfigured) : m_llmConfigured;
    const QString newLlmErr = snap.contains(QStringLiteral("llm_error")) ? snap.value(QStringLiteral("llm_error")).toString() : m_llmConfigError;
    if ((!newProv.isEmpty() && newProv != m_provider) ||
        (!newModel.isEmpty() && newModel != m_model) ||
        (!newFmt.isEmpty() && newFmt != m_apiFormat) ||
        (!rawEffort.isEmpty() && rawEffort != m_reasoningEffort) ||
        (hasBudget && newBudget != m_thinkingBudget) ||
        (!newUrl.isEmpty() && newUrl != m_baseUrl) ||
        (hasLlmFlag && (newLlmConfigured != m_llmConfigured || newLlmErr != m_llmConfigError)) ||
        (!newMode.isEmpty() && newMode != m_interlockMode)) {
        if (!newProv.isEmpty()) m_provider = newProv;
        if (!newModel.isEmpty()) m_model = newModel;
        if (!newFmt.isEmpty()) m_apiFormat = newFmt;
        if (!rawEffort.isEmpty()) m_reasoningEffort = rawEffort;
        if (hasBudget) m_thinkingBudget = newBudget;
        if (!newUrl.isEmpty()) m_baseUrl = newUrl;
        if (hasLlmFlag) {
            m_llmConfigured = newLlmConfigured;
            m_llmConfigError = newLlmErr;
        }
        if (!newMode.isEmpty()) m_interlockMode = newMode;
        emit configChanged();
    }

    m_statusCard = snap.value(QStringLiteral("status_card")).toString();

    const QJsonObject tel = snap.value(QStringLiteral("telemetry")).toObject();
    const QJsonObject artifacts = tel.value(QStringLiteral("artifacts")).toObject();
    const QJsonObject elfObj = artifacts.value(QStringLiteral("elf")).toObject();
    const QJsonObject svdObj = artifacts.value(QStringLiteral("svd")).toObject();
    const QJsonObject iocObj = artifacts.value(QStringLiteral("ioc")).toObject();

    QVariantMap targetMap;
    targetMap.insert(QStringLiteral("projectDir"), tel.value(QStringLiteral("project_dir")).toString());
    targetMap.insert(QStringLiteral("device"), tel.value(QStringLiteral("device")).toString());
    targetMap.insert(QStringLiteral("core"), tel.value(QStringLiteral("core")).toString());
    targetMap.insert(QStringLiteral("buildSystem"), tel.value(QStringLiteral("build_system")).toString());
    targetMap.insert(QStringLiteral("elfPath"), elfObj.value(QStringLiteral("path")).toString());
    targetMap.insert(QStringLiteral("elfExists"), elfObj.value(QStringLiteral("exists")).toBool(false));
    targetMap.insert(QStringLiteral("elfSizeBytes"), elfObj.value(QStringLiteral("size_bytes")).toInteger(0));
    targetMap.insert(QStringLiteral("elfStale"), elfObj.value(QStringLiteral("stale")).toBool(false));
    targetMap.insert(QStringLiteral("svdPath"), svdObj.value(QStringLiteral("path")).toString());
    targetMap.insert(QStringLiteral("svdExists"), svdObj.value(QStringLiteral("exists")).toBool(false));
    targetMap.insert(QStringLiteral("iocPath"), iocObj.value(QStringLiteral("path")).toString());
    targetMap.insert(QStringLiteral("iocExists"), iocObj.value(QStringLiteral("exists")).toBool(false));
    m_target = targetMap;

    if (!m_demoMode) {
        syncElfWatcher(targetMap.value(QStringLiteral("elfPath")).toString());
    }

    const QJsonObject probeObj = tel.value(QStringLiteral("probe")).toObject();
    QVariantMap probeMap;
    probeMap.insert(QStringLiteral("connected"), probeObj.value(QStringLiteral("connected")).toBool(false));
    if (probeObj.value(QStringLiteral("halted")).isBool()) {
        probeMap.insert(QStringLiteral("halted"), probeObj.value(QStringLiteral("halted")).toBool());
    }
    probeMap.insert(QStringLiteral("device"), probeObj.value(QStringLiteral("device")).toString());
    probeMap.insert(QStringLiteral("backend"), probeObj.value(QStringLiteral("backend")).toString());
    probeMap.insert(QStringLiteral("interface"), probeObj.value(QStringLiteral("interface")).toString());
    probeMap.insert(QStringLiteral("serialNo"), probeObj.value(QStringLiteral("serial_no")).toString());
    probeMap.insert(QStringLiteral("error"), probeObj.value(QStringLiteral("error")).toString());
    probeMap.insert(QStringLiteral("faultActive"), probeObj.value(QStringLiteral("fault_active")).toBool(false));
    probeMap.insert(QStringLiteral("ipsr"), probeObj.value(QStringLiteral("ipsr")).toInt(0));
    probeMap.insert(QStringLiteral("exceptionName"), probeObj.value(QStringLiteral("exception_name")).toString());
    m_probe = probeMap;

    if (!m_demoMode && targetMap.value(QStringLiteral("svdExists")).toBool() && m_svdPeripherals.isEmpty() && !m_svdLoading) {
        loadSvdPeripherals();
    }

    const QJsonObject tlogs = tel.value(QStringLiteral("logs")).toObject();
    const QJsonObject rttTel = tlogs.value(QStringLiteral("rtt")).toObject();
    QVariantMap rttMap;
    rttMap.insert(QStringLiteral("running"), rttTel.value(QStringLiteral("running")).toBool(false));
    rttMap.insert(QStringLiteral("channel"), rttTel.value(QStringLiteral("channel")).toInt(0));
    rttMap.insert(QStringLiteral("bufferedLines"), rttTel.value(QStringLiteral("buffered_lines")).toInt(0));
    rttMap.insert(QStringLiteral("bytesReceived"), rttTel.value(QStringLiteral("bytes_received")).toInteger(0));
    rttMap.insert(QStringLiteral("lastError"), rttTel.value(QStringLiteral("last_error")).toString());
    m_rtt = rttMap;

    const QJsonObject uartTel = tlogs.value(QStringLiteral("uart")).toObject();
    QVariantMap uartMap;
    uartMap.insert(QStringLiteral("running"), uartTel.value(QStringLiteral("running")).toBool(false));
    uartMap.insert(QStringLiteral("port"), uartTel.value(QStringLiteral("port")).toString());
    uartMap.insert(QStringLiteral("baudrate"), uartTel.value(QStringLiteral("baudrate")).toInt(115200));
    uartMap.insert(QStringLiteral("bufferedLines"), uartTel.value(QStringLiteral("buffered_lines")).toInt(0));
    uartMap.insert(QStringLiteral("bytesReceived"), uartTel.value(QStringLiteral("bytes_received")).toInteger(0));
    uartMap.insert(QStringLiteral("lastError"), uartTel.value(QStringLiteral("last_error")).toString());
    m_uart = uartMap;

    const QJsonObject logsSection = snap.value(QStringLiteral("logs")).toObject();
    const QJsonArray rttEntries = logsSection.value(QStringLiteral("rtt")).toObject().value(QStringLiteral("entries")).toArray();
    if (!rttEntries.isEmpty() && m_rttLogs->rowCount() == 0) {
        m_rttLogs->appendEntries(parseLogEntriesArray(rttEntries));
    }
    const QJsonArray uartEntries = logsSection.value(QStringLiteral("uart")).toObject().value(QStringLiteral("entries")).toArray();
    if (!uartEntries.isEmpty() && m_uartLogs->rowCount() == 0) {
        m_uartLogs->appendEntries(parseLogEntriesArray(uartEntries));
    }

    const QJsonArray watchExprsJson = snap.value(QStringLiteral("watch_exprs")).toArray();
    QStringList exprList = m_watchExprs;
    if (!watchExprsJson.isEmpty()) {
        exprList.clear();
        for (const QJsonValue &v : watchExprsJson) {
            exprList.append(v.toString());
        }
    }
    m_watch->updateFromSnapshot(snap.value(QStringLiteral("watch")).toObject(), exprList);

    const QJsonValue rtosVal = snap.value(QStringLiteral("rtos"));
    if (rtosVal.isObject()) {
        const QJsonObject ro = rtosVal.toObject();
        QVariantMap rtosMap;
        rtosMap.insert(QStringLiteral("rtos"), ro.value(QStringLiteral("rtos")).toString());
        rtosMap.insert(QStringLiteral("elfPath"), ro.value(QStringLiteral("elf_path")).toString());
        if (!ro.value(QStringLiteral("tick_count")).isNull()) {
            rtosMap.insert(QStringLiteral("tickCount"), ro.value(QStringLiteral("tick_count")).toInteger(0));
        }
        if (ro.value(QStringLiteral("scheduler_running")).isBool()) {
            rtosMap.insert(QStringLiteral("schedulerRunning"), ro.value(QStringLiteral("scheduler_running")).toBool());
        }
        const QString curTask = ro.value(QStringLiteral("current_task")).toString();
        rtosMap.insert(QStringLiteral("currentTask"), curTask);
        rtosMap.insert(QStringLiteral("error"), ro.value(QStringLiteral("error")).toString());
        rtosMap.insert(QStringLiteral("probeConnected"), ro.value(QStringLiteral("probe_connected")).toBool(true));
        rtosMap.insert(QStringLiteral("elfMismatch"), ro.value(QStringLiteral("elf_mismatch")).toBool(false));
        rtosMap.insert(QStringLiteral("elfMismatchDetail"), ro.value(QStringLiteral("elf_mismatch_detail")).toString());
        if (ro.contains(QStringLiteral("reported_task_count")) && !ro.value(QStringLiteral("reported_task_count")).isNull()) {
            rtosMap.insert(QStringLiteral("reportedTaskCount"), ro.value(QStringLiteral("reported_task_count")).toInteger(0));
        }
        m_rtos = rtosMap;
        m_rtosTasks->updateTasks(ro.value(QStringLiteral("tasks")).toArray(), curTask);
        m_rtosHazards->updateHazards(ro.value(QStringLiteral("hazards")).toArray());
    } else {
        m_rtos.clear();
        m_rtosTasks->clear();
        m_rtosHazards->clear();
    }

    const QJsonArray auditArr = snap.contains(QStringLiteral("audit"))
                                    ? snap.value(QStringLiteral("audit")).toArray()
                                    : tel.value(QStringLiteral("recent_audit")).toArray();
    m_audit->updateEntries(auditArr);

    emit telemetryChanged();
}

void WorkbenchController::sendMessage(const QString &text, const QVariantList &attachments) {
    const QString trimmed = text.trimmed();
    if ((trimmed.isEmpty() && attachments.isEmpty()) || m_turnRunning) {
        return;
    }
    if (m_engine->isRunning() && !m_llmConfigured && !isLocalSlashCommand(trimmed)) {
        emit aiSetupRequired(m_llmConfigError);
        return;
    }
    m_demoSeeded = false;
    m_lastUserText = trimmed;
    m_lastUserAttachments = attachments;
    const QString displayText = trimmed.isEmpty() ? tr("[Attached image(s)]") : trimmed;
    m_conversation->appendUserMessage(displayText, QString(), attachments);

    if (!m_engine->isRunning()) {
        m_conversation->addNotice(QStringLiteral("error"), tr("Backend engine is not running."));
        return;
    }

    m_turnRunning = true;
    m_agentPhase = QStringLiteral("waiting");
    m_turnStartedMs = QDateTime::currentMSecsSinceEpoch();
    m_currentStep = 0;
    m_currentToolTitle.clear();
    emit agentPhaseChanged();
    emit turnRunningChanged();
    updatePollingRate();

    QJsonObject params;
    params.insert(QStringLiteral("message"), trimmed);
    if (!attachments.isEmpty()) {
        QJsonArray attArr;
        for (const QVariant &v : attachments) {
            const QVariantMap m = v.toMap();
            const QString b64 = m.value(QStringLiteral("data_base64")).toString();
            if (b64.isEmpty()) {
                continue;
            }
            QJsonObject attObj;
            attObj.insert(QStringLiteral("name"), m.value(QStringLiteral("name"), QStringLiteral("image.png")).toString());
            attObj.insert(QStringLiteral("mime_type"), m.value(QStringLiteral("mime_type"), QStringLiteral("image/png")).toString());
            attObj.insert(QStringLiteral("data_base64"), b64);
            if (m.contains(QStringLiteral("size_bytes"))) {
                attObj.insert(QStringLiteral("size_bytes"), m.value(QStringLiteral("size_bytes")).toLongLong());
            }
            attArr.append(attObj);
        }
        if (!attArr.isEmpty()) {
            params.insert(QStringLiteral("attachments"), attArr);
        }
    }
    m_engine->sendRequest(QStringLiteral("chat"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok) {
            m_conversation->finishReasoning();
            m_conversation->finishAssistantMessage();
            m_agentPhase = QStringLiteral("idle");
            m_currentToolTitle.clear();
            emit agentPhaseChanged();
            if (m_turnRunning) {
                m_turnRunning = false;
                emit turnRunningChanged();
                updatePollingRate();
            }
            m_conversation->addNotice(QStringLiteral("error"), err);
        }
    });
}

void WorkbenchController::retryLastTurn() {
    if ((!m_lastUserText.isEmpty() || !m_lastUserAttachments.isEmpty()) && !m_turnRunning) {
        sendMessage(m_lastUserText, m_lastUserAttachments);
    }
}

void WorkbenchController::requestContextSuggestions(const QString &query) {
    const QString cleanQ = query.trimmed();
    if (m_demoMode || !m_engine->isRunning()) {
        const QString ql = cleanQ.toLower();
        const QVariantList sample = {
            QVariantMap{{QStringLiteral("token"), QStringLiteral("@rtos")}, {QStringLiteral("kind"), QStringLiteral("builtin")}, {QStringLiteral("label"), tr("RTOS Tasks & Stacks")}, {QStringLiteral("detail"), tr("Live RTOS task states & stack watermarks")}},
            QVariantMap{{QStringLiteral("token"), QStringLiteral("@rtt")}, {QStringLiteral("kind"), QStringLiteral("builtin")}, {QStringLiteral("label"), tr("RTT Recent Logs")}, {QStringLiteral("detail"), tr("Attach latest 40 RTT lines")}},
            QVariantMap{{QStringLiteral("token"), QStringLiteral("@uart")}, {QStringLiteral("kind"), QStringLiteral("builtin")}, {QStringLiteral("label"), tr("UART Recent Logs")}, {QStringLiteral("detail"), tr("Attach latest 40 UART lines")}},
            QVariantMap{{QStringLiteral("token"), QStringLiteral("@fault")}, {QStringLiteral("kind"), QStringLiteral("builtin")}, {QStringLiteral("label"), tr("SCB Fault Registers")}, {QStringLiteral("detail"), tr("Attach Cortex-M ICSR/CFSR/HFSR registers")}},
            QVariantMap{{QStringLiteral("token"), QStringLiteral("@file:Core/Src/main.c")}, {QStringLiteral("kind"), QStringLiteral("file")}, {QStringLiteral("label"), QStringLiteral("main.c")}, {QStringLiteral("detail"), QStringLiteral("Core/Src/main.c")}},
            QVariantMap{{QStringLiteral("token"), QStringLiteral("@file:Core/Src/usart.c")}, {QStringLiteral("kind"), QStringLiteral("file")}, {QStringLiteral("label"), QStringLiteral("usart.c")}, {QStringLiteral("detail"), QStringLiteral("Core/Src/usart.c")}},
            QVariantMap{{QStringLiteral("token"), QStringLiteral("@symbol:g_foc_iq_ma")}, {QStringLiteral("kind"), QStringLiteral("symbol")}, {QStringLiteral("label"), QStringLiteral("g_foc_iq_ma")}, {QStringLiteral("detail"), QStringLiteral("int32_t @ 0x20000410")}},
        };
        QVariantList filtered;
        for (const QVariant &itemVar : sample) {
            const QVariantMap item = itemVar.toMap();
            if (ql.isEmpty() ||
                item.value(QStringLiteral("token")).toString().toLower().contains(ql) ||
                item.value(QStringLiteral("label")).toString().toLower().contains(ql)) {
                filtered.append(item);
            }
        }
        m_contextSuggestions = filtered;
        emit contextSuggestionsChanged();
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("query"), cleanQ);
    params.insert(QStringLiteral("kind"), QStringLiteral("all"));
    params.insert(QStringLiteral("limit"), 14);
    m_engine->sendRequest(QStringLiteral("context_suggest"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (!ok) {
            return;
        }
        QVariantList list;
        const QJsonArray items = res.value(QStringLiteral("items")).toArray();
        list.reserve(items.size());
        for (const QJsonValue &v : items) {
            if (v.isObject()) {
                list.append(v.toObject().toVariantMap());
            }
        }
        m_contextSuggestions = list;
        emit contextSuggestionsChanged();
    });
}

void WorkbenchController::clearContextSuggestions() {
    if (!m_contextSuggestions.isEmpty()) {
        m_contextSuggestions.clear();
        emit contextSuggestionsChanged();
    }
}

void WorkbenchController::refreshWorkspaceChanges() {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("list"));
    m_engine->sendRequest(QStringLiteral("changes"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok) {
            m_workspaceChanges = parseChangesArray(res.value(QStringLiteral("changes")).toArray());
            emit workspaceChangesChanged();
        }
    });
}

void WorkbenchController::revertWorkspaceChange(const QString &relPath) {
    const QString cleanPath = relPath.trimmed();
    if (cleanPath.isEmpty()) {
        return;
    }
    if (m_demoMode || !m_engine->isRunning()) {
        for (int i = 0; i < m_workspaceChanges.size(); ++i) {
            if (m_workspaceChanges.at(i).toMap().value(QStringLiteral("path")).toString() == cleanPath) {
                m_workspaceChanges.removeAt(i);
                emit workspaceChangesChanged();
                emit workspaceChangeReverted(cleanPath, true, tr("Reverted %1").arg(cleanPath));
                return;
            }
        }
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("revert"));
    params.insert(QStringLiteral("path"), cleanPath);
    m_engine->sendRequest(QStringLiteral("changes"), params, [this, cleanPath](bool ok, const QJsonObject &, const QString &err) {
        refreshWorkspaceChanges();
        if (ok) {
            emit workspaceChangeReverted(cleanPath, true, tr("Reverted %1").arg(cleanPath));
        } else {
            emit workspaceChangeReverted(cleanPath, false, err.isEmpty() ? tr("Failed to revert %1").arg(cleanPath) : err);
        }
    });
}

void WorkbenchController::revertAllWorkspaceChanges() {
    if (m_demoMode || !m_engine->isRunning()) {
        const int prev = m_workspaceChanges.size();
        m_workspaceChanges.clear();
        emit workspaceChangesChanged();
        emit workspaceChangeReverted(QString(), true, tr("Reverted %1 modified file(s)").arg(prev));
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("revert_all"));
    m_engine->sendRequest(QStringLiteral("changes"), params, [this](bool ok, const QJsonObject &res, const QString &err) {
        refreshWorkspaceChanges();
        const int cnt = res.value(QStringLiteral("count")).toInt(0);
        if (ok) {
            emit workspaceChangeReverted(QString(), true, tr("Reverted %1 modified file(s)").arg(cnt));
        } else {
            emit workspaceChangeReverted(QString(), false, err.isEmpty() ? tr("Failed to revert changes") : err);
        }
    });
}

void WorkbenchController::compactConversation() {
    if (m_demoMode || !m_engine->isRunning()) {
        const int cnt = m_conversation->rowCount();
        m_conversation->addNotice(QStringLiteral("info"), tr("Context compacted (demo preview: %1 items)").arg(cnt));
        emit conversationCompacted(true, cnt, cnt);
        return;
    }
    m_engine->sendRequest(QStringLiteral("compact"), QJsonObject(), [this](bool ok, const QJsonObject &res, const QString &err) {
        if (!ok) {
            m_conversation->addNotice(QStringLiteral("error"), err.isEmpty() ? tr("Failed to compact conversation") : err);
            return;
        }
        const bool compacted = res.value(QStringLiteral("compacted")).toBool(false);
        const int prevCount = res.value(QStringLiteral("previous_count")).toInt(0);
        const int newCount = res.value(QStringLiteral("message_count")).toInt(0);
        m_conversation->addNotice(
            QStringLiteral("info"),
            compacted
                ? tr("Conversation context compacted (%1 -> %2 messages)").arg(prevCount).arg(newCount)
                : tr("Conversation is already compact (%1 messages)").arg(newCount));
        emit conversationCompacted(compacted, prevCount, newCount);
    });
}

void WorkbenchController::abortTurn() {
    if (!m_engine->isRunning()) {
        return;
    }
    m_engine->sendRequest(QStringLiteral("cancel"), QJsonObject(), [this](bool, const QJsonObject &, const QString &) {
        m_conversation->finishReasoning();
        m_conversation->finishAssistantMessage();
        m_agentPhase = QStringLiteral("idle");
        m_currentToolTitle.clear();
        emit agentPhaseChanged();
        if (m_turnRunning) {
            m_turnRunning = false;
            emit turnRunningChanged();
            updatePollingRate();
        }
    });
}

void WorkbenchController::resolveApproval(const QString &requestId,
                                          bool approved,
                                          const QString &scope,
                                          const QString &reason) {
    removeApprovalById(requestId);
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("request_id"), requestId);
    params.insert(QStringLiteral("approved"), approved);
    params.insert(QStringLiteral("scope"), approved ? scope : QStringLiteral("deny"));
    params.insert(QStringLiteral("reason"), reason);
    m_engine->sendRequest(QStringLiteral("resolve_approval"), params);
}

void WorkbenchController::setInterlockMode(const QString &mode) {
    const QString norm = mode.trimmed().toLower();
    if (m_settings) {
        m_settings->setInterlockMode(norm);
    }
    m_interlockMode = norm;
    emit configChanged();

    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("mode"), norm);
        m_engine->sendRequest(QStringLiteral("set_mode"), params);
    }
}

void WorkbenchController::openProject(const QString &pathOrUrl) {
    QString path = pathOrUrl.trimmed();
    const QUrl url(path);
    if (url.isLocalFile()) {
        path = url.toLocalFile();
    }
    if (path.isEmpty()) {
        return;
    }
    path = QDir::cleanPath(path);
    if (m_settings) {
        m_settings->setProjectDir(path);
        m_settings->addRecentProject(path);
    }
    m_target.insert(QStringLiteral("projectDir"), path);
    m_target.insert(QStringLiteral("elfPath"), QString());
    m_target.insert(QStringLiteral("elfExists"), false);
    m_lastBuild.clear();
    m_footprint.clear();
    m_crashReport.clear();
    m_svdPeripherals.clear();
    m_svdRegisters.clear();
    m_peripheralDiagnosis.clear();
    m_cycleReport.clear();
    m_pcProfileReport.clear();
    m_watchpointReport.clear();
    m_logicReport.clear();
    m_hilSuites.clear();
    m_hilReport.clear();
    syncElfWatcher(QString());
    if (m_elfUpdatedNotice || !m_elfUpdatedPath.isEmpty()) {
        m_elfUpdatedNotice = false;
        m_elfUpdatedPath.clear();
        emit elfUpdatedChanged();
    }
    emit buildStateChanged();
    emit footprintChanged();
    emit crashReportChanged();
    emit svdDataChanged();
    emit doctorReportChanged();
    emit traceDataChanged();
    emit logicReportChanged();
    emit hilDataChanged();
    emit telemetryChanged();

    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("project_dir"), path);
        m_engine->sendRequest(QStringLiteral("configure"), params, [this](bool ok, const QJsonObject &, const QString &) {
            if (ok) {
                refreshSnapshot();
                refreshSessions();
                listHilSuites();
            }
        });
    }
}

void WorkbenchController::newSession() {
    if (!m_engine->isRunning()) {
        m_conversation->clear();
        setTokenUsageText(QString());
        if (!m_workspaceChanges.isEmpty()) {
            m_workspaceChanges.clear();
            emit workspaceChangesChanged();
        }
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("new"));
    params.insert(QStringLiteral("cancel_active"), true);
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this](bool ok, const QJsonObject &res, const QString &err) {
        if (!ok) {
            if (!err.isEmpty()) {
                m_conversation->addNotice(QStringLiteral("error"), err);
            }
            return;
        }
        m_conversation->clear();
        setTokenUsageText(QString());
        if (!m_workspaceChanges.isEmpty()) {
            m_workspaceChanges.clear();
            emit workspaceChangesChanged();
        }
        if (m_turnRunning) {
            m_turnRunning = false;
            emit turnRunningChanged();
            updatePollingRate();
        }
        m_agentPhase = QStringLiteral("idle");
        m_currentToolTitle.clear();
        emit agentPhaseChanged();
        m_sessionId = res.value(QStringLiteral("session_id")).toString();
        m_sessions->setCurrentSessionId(m_sessionId);
        emit sessionChanged();
        refreshSessions();
    });
}

void WorkbenchController::loadSession(const QString &sessionId) {
    if (sessionId.isEmpty() || !m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("load"));
    params.insert(QStringLiteral("session_id"), sessionId);
    params.insert(QStringLiteral("cancel_active"), true);
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this](bool ok, const QJsonObject &res, const QString &err) {
        if (!ok) {
            m_conversation->addNotice(QStringLiteral("error"), err);
            return;
        }
        if (m_turnRunning) {
            m_turnRunning = false;
            emit turnRunningChanged();
            updatePollingRate();
        }
        m_agentPhase = QStringLiteral("idle");
        m_currentToolTitle.clear();
        emit agentPhaseChanged();
        m_sessionId = res.value(QStringLiteral("session_id")).toString();
        m_sessions->setCurrentSessionId(m_sessionId);
        m_conversation->loadFromSessionMessages(res.value(QStringLiteral("messages")).toArray());
        emit sessionChanged();
    });
}

void WorkbenchController::refreshSessions() {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("list"));
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok) {
            const QString cur = res.value(QStringLiteral("current_session_id")).toString(m_sessionId);
            m_sessions->updateSessions(res.value(QStringLiteral("sessions")).toArray(), cur);
        }
    });
}

void WorkbenchController::setSessionArchived(const QString &sessionId, bool archived) {
    const QString sid = sessionId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    m_sessions->updateSessionMetaLocal(sid, true, archived, false, false, false, QString(), false, {});
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("update_meta"));
    params.insert(QStringLiteral("session_id"), sid);
    params.insert(QStringLiteral("archived"), archived);
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok && res.contains(QStringLiteral("sessions"))) {
            const QString cur = res.value(QStringLiteral("current_session_id")).toString(m_sessionId);
            m_sessions->updateSessions(res.value(QStringLiteral("sessions")).toArray(), cur);
        }
    });
}

void WorkbenchController::setSessionPinned(const QString &sessionId, bool pinned) {
    const QString sid = sessionId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    m_sessions->updateSessionMetaLocal(sid, false, false, true, pinned, false, QString(), false, {});
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("update_meta"));
    params.insert(QStringLiteral("session_id"), sid);
    params.insert(QStringLiteral("pinned"), pinned);
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok && res.contains(QStringLiteral("sessions"))) {
            const QString cur = res.value(QStringLiteral("current_session_id")).toString(m_sessionId);
            m_sessions->updateSessions(res.value(QStringLiteral("sessions")).toArray(), cur);
        }
    });
}

void WorkbenchController::setSessionTags(const QString &sessionId, const QStringList &tags) {
    const QString sid = sessionId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    QStringList cleanTags;
    QJsonArray tagArr;
    for (const QString &t : tags) {
        const QString s = t.trimmed();
        if (!s.isEmpty() && !cleanTags.contains(s)) {
            cleanTags.append(s);
            tagArr.append(s);
        }
    }
    m_sessions->updateSessionMetaLocal(sid, false, false, false, false, false, QString(), true, cleanTags);
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("update_meta"));
    params.insert(QStringLiteral("session_id"), sid);
    params.insert(QStringLiteral("tags"), tagArr);
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok && res.contains(QStringLiteral("sessions"))) {
            const QString cur = res.value(QStringLiteral("current_session_id")).toString(m_sessionId);
            m_sessions->updateSessions(res.value(QStringLiteral("sessions")).toArray(), cur);
        }
    });
}

void WorkbenchController::renameSession(const QString &sessionId, const QString &title) {
    const QString sid = sessionId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    m_sessions->updateSessionMetaLocal(sid, false, false, false, false, true, title.trimmed(), false, {});
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("update_meta"));
    params.insert(QStringLiteral("session_id"), sid);
    params.insert(QStringLiteral("title"), title.trimmed());
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok && res.contains(QStringLiteral("sessions"))) {
            const QString cur = res.value(QStringLiteral("current_session_id")).toString(m_sessionId);
            m_sessions->updateSessions(res.value(QStringLiteral("sessions")).toArray(), cur);
        }
    });
}

void WorkbenchController::deleteSession(const QString &sessionId) {
    const QString sid = sessionId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    m_sessions->removeSessionLocal(sid);
    const bool deletingActive = (sid == m_sessionId);
    if (deletingActive) {
        m_conversation->clear();
        setTokenUsageText(QString());
    }
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("delete"));
    params.insert(QStringLiteral("session_id"), sid);
    params.insert(QStringLiteral("cancel_active"), true);
    m_engine->sendRequest(QStringLiteral("sessions"), params, [this, deletingActive](bool ok, const QJsonObject &res, const QString &err) {
        if (!ok) {
            if (!err.isEmpty()) {
                m_conversation->addNotice(QStringLiteral("error"), err);
            }
            refreshSessions();
            return;
        }
        const QString cur = res.value(QStringLiteral("current_session_id")).toString(m_sessionId);
        if (deletingActive && !cur.isEmpty() && cur != m_sessionId) {
            m_sessionId = cur;
            if (m_turnRunning) {
                m_turnRunning = false;
                emit turnRunningChanged();
                updatePollingRate();
            }
            m_agentPhase = QStringLiteral("idle");
            m_currentToolTitle.clear();
            emit agentPhaseChanged();
            emit sessionChanged();
        }
        if (res.contains(QStringLiteral("sessions"))) {
            m_sessions->updateSessions(res.value(QStringLiteral("sessions")).toArray(), cur);
        }
    });
}

void WorkbenchController::addWatch(const QString &expr) {
    const QString cleaned = expr.trimmed();
    if (cleaned.isEmpty()) {
        return;
    }
    if (!m_watchExprs.contains(cleaned)) {
        m_watchExprs.append(cleaned);
        if (m_settings) {
            m_settings->setWatchExpressions(m_watchExprs);
        }
    }
    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("action"), QStringLiteral("add"));
        params.insert(QStringLiteral("expression"), cleaned);
        m_engine->sendRequest(QStringLiteral("watch"), params, [this](bool ok, const QJsonObject &, const QString &) {
            if (ok) {
                refreshSnapshot();
            }
        });
    }
}

void WorkbenchController::removeWatch(const QString &expr) {
    m_watchExprs.removeAll(expr);
    if (m_settings) {
        m_settings->setWatchExpressions(m_watchExprs);
    }
    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("action"), QStringLiteral("remove"));
        params.insert(QStringLiteral("expression"), expr);
        m_engine->sendRequest(QStringLiteral("watch"), params, [this](bool ok, const QJsonObject &, const QString &) {
            if (ok) {
                refreshSnapshot();
            }
        });
    }
}

void WorkbenchController::clearWatch() {
    m_watchExprs.clear();
    if (m_settings) {
        m_settings->setWatchExpressions(m_watchExprs);
    }
    m_watch->clear();
    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("action"), QStringLiteral("clear"));
        m_engine->sendRequest(QStringLiteral("watch"), params);
    }
}

void WorkbenchController::clearWatchSuggestions() {
    if (!m_watchSuggestions.isEmpty()) {
        m_watchSuggestions.clear();
        emit watchSuggestionsChanged();
    }
}

void WorkbenchController::searchWatchSymbols(const QString &query) {
    const QString q = query.trimmed();
    if (m_demoMode) {
        static const QList<QVariantMap> kDemoSyms = {
            {{QStringLiteral("expr"), QStringLiteral("g_foc_iq_ma")}, {QStringLiteral("type_name"), QStringLiteral("int32_t")}, {QStringLiteral("address_hex"), QStringLiteral("0x20000410")}, {QStringLiteral("kind"), QStringLiteral("int")}},
            {{QStringLiteral("expr"), QStringLiteral("g_pwm_duty_pct")}, {QStringLiteral("type_name"), QStringLiteral("float")}, {QStringLiteral("address_hex"), QStringLiteral("0x20000418")}, {QStringLiteral("kind"), QStringLiteral("float")}},
            {{QStringLiteral("expr"), QStringLiteral("g_vbus_mv")}, {QStringLiteral("type_name"), QStringLiteral("uint32_t")}, {QStringLiteral("address_hex"), QStringLiteral("0x20000420")}, {QStringLiteral("kind"), QStringLiteral("int")}},
            {{QStringLiteral("expr"), QStringLiteral("g_foc_ctrl")}, {QStringLiteral("type_name"), QStringLiteral("struct FocCtrl")}, {QStringLiteral("address_hex"), QStringLiteral("0x20000800")}, {QStringLiteral("kind"), QStringLiteral("struct")}},
        };
        QVariantList filtered;
        for (const QVariantMap &item : kDemoSyms) {
            if (q.isEmpty() || item.value(QStringLiteral("expr")).toString().contains(q, Qt::CaseInsensitive)) {
                filtered.append(item);
            }
        }
        m_watchSuggestions = filtered;
        emit watchSuggestionsChanged();
        return;
    }

    if (!m_engine->isRunning()) {
        clearWatchSuggestions();
        return;
    }

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("search"));
    params.insert(QStringLiteral("query"), q);
    params.insert(QStringLiteral("limit"), 18);

    m_engine->sendRequest(QStringLiteral("watch"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (ok) {
            QVariantList next;
            const QJsonArray arr = res.value(QStringLiteral("symbols")).toArray();
            for (const QJsonValue &v : arr) {
                next.append(v.toObject().toVariantMap());
            }
            m_watchSuggestions = next;
        } else {
            m_watchSuggestions.clear();
        }
        emit watchSuggestionsChanged();
    });
}

void WorkbenchController::writeWatchValue(const QString &expr, const QString &newValue) {
    const QString cleanExpr = expr.trimmed();
    const QString cleanVal = newValue.trimmed();
    if (cleanExpr.isEmpty() || cleanVal.isEmpty() || m_watchWriting) {
        return;
    }
    if (m_demoMode) {
        emit watchWriteFinished(cleanExpr, true, tr("Wrote %1 = %2 (demo)").arg(cleanExpr, cleanVal));
        return;
    }
    if (!m_engine->isRunning()) {
        emit watchWriteFinished(cleanExpr, false, tr("Backend engine is offline."));
        return;
    }

    m_watchWriting = true;
    emit watchWritingChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("write"));
    params.insert(QStringLiteral("expression"), cleanExpr);
    params.insert(QStringLiteral("value"), cleanVal);
    if (m_settings && !m_settings->probeBackend().isEmpty()) {
        params.insert(QStringLiteral("backend"), m_settings->probeBackend());
    }
    const QString dev = m_target.value(QStringLiteral("device")).toString();
    if (!dev.isEmpty()) {
        params.insert(QStringLiteral("device"), dev);
    }

    m_engine->sendRequest(
        QStringLiteral("watch"),
        params,
        [this, cleanExpr, cleanVal](bool ok, const QJsonObject &res, const QString &err) {
            m_watchWriting = false;
            emit watchWritingChanged();
            if (ok) {
                const QString rb = res.value(QStringLiteral("readback")).toObject().value(QStringLiteral("display")).toString(cleanVal);
                const QString msg = tr("Updated %1 = %2").arg(cleanExpr, rb);
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[watch] ") + msg,
                    QStringLiteral("info"));
                emit watchWriteFinished(cleanExpr, true, msg);
                refreshSnapshot();
            } else {
                const QString msg = err.isEmpty() ? tr("Failed to write %1").arg(cleanExpr) : err;
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[watch] ") + msg,
                    QStringLiteral("error"));
                emit watchWriteFinished(cleanExpr, false, msg);
            }
        },
        30000);
}

void WorkbenchController::probeConnect(const QString &backend, const QString &device, const QString &serialNo) {
    const QString reqBackend = backend.trimmed().toLower();
    const QString reqDevice = device.trimmed();
    const QString reqSerial = serialNo.trimmed();
    if (!reqBackend.isEmpty() && m_settings) {
        m_settings->setProbeBackend(reqBackend);
    }
    if (!m_engine->isRunning()) {
        const QString msg = tr("Backend engine is offline.");
        m_probe.insert(QStringLiteral("connected"), false);
        m_probe.insert(QStringLiteral("error"), msg);
        emit telemetryChanged();
        emit probeActionFinished(QStringLiteral("connect"), false, msg);
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("connect"));
    if (!reqBackend.isEmpty()) {
        params.insert(QStringLiteral("backend"), reqBackend);
    }
    if (!reqDevice.isEmpty()) {
        params.insert(QStringLiteral("device"), reqDevice);
    }
    if (!reqSerial.isEmpty()) {
        params.insert(QStringLiteral("serial_no"), reqSerial);
    }
    m_engine->sendRequest(QStringLiteral("probe"), params, [this, reqBackend, reqDevice](bool ok, const QJsonObject &res, const QString &err) {
        if (ok) {
            const QString dev = res.value(QStringLiteral("device")).toString(reqDevice.isEmpty() ? QStringLiteral("target") : reqDevice);
            const QString be = res.value(QStringLiteral("backend")).toString(reqBackend.isEmpty() ? QStringLiteral("jlink") : reqBackend);
            m_probe.insert(QStringLiteral("connected"), res.value(QStringLiteral("connected")).toBool(true));
            if (res.value(QStringLiteral("halted")).isBool()) {
                m_probe.insert(QStringLiteral("halted"), res.value(QStringLiteral("halted")).toBool());
            }
            m_probe.insert(QStringLiteral("device"), dev);
            m_probe.insert(QStringLiteral("backend"), be);
            m_probe.insert(QStringLiteral("interface"), res.value(QStringLiteral("interface")).toString());
            m_probe.insert(QStringLiteral("serialNo"), res.value(QStringLiteral("serial_no")).toString());
            m_probe.insert(QStringLiteral("error"), QString());
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("connect"), true, tr("Connected to %1 via %2").arg(dev, be));
        } else {
            const QString msg = err.isEmpty() ? tr("Probe connect failed") : err;
            m_probe.insert(QStringLiteral("connected"), false);
            if (!reqBackend.isEmpty()) {
                m_probe.insert(QStringLiteral("backend"), reqBackend);
            }
            if (!reqDevice.isEmpty()) {
                m_probe.insert(QStringLiteral("device"), reqDevice);
            }
            m_probe.insert(QStringLiteral("error"), msg);
            m_engineLogs->appendEntry(
                0,
                static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                QStringLiteral("[probe] ") + msg,
                QStringLiteral("error"));
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("connect"), false, msg);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::probeDisconnect() {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("disconnect"));
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (ok) {
            m_probe.insert(QStringLiteral("connected"), false);
            m_probe.insert(QStringLiteral("error"), QString());
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("disconnect"), true, tr("Probe disconnected"));
        } else if (!err.isEmpty()) {
            m_probe.insert(QStringLiteral("error"), err);
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("disconnect"), false, err);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::probeHalt() {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("halt"));
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok) {
            const QString msg = err.isEmpty() ? tr("Probe halt failed") : err;
            m_probe.insert(QStringLiteral("error"), msg);
            m_engineLogs->appendEntry(
                0,
                static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                QStringLiteral("[probe] ") + msg,
                QStringLiteral("error"));
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("halt"), false, msg);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::probeResume() {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("resume"));
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok) {
            const QString msg = err.isEmpty() ? tr("Probe resume failed") : err;
            m_probe.insert(QStringLiteral("error"), msg);
            m_engineLogs->appendEntry(
                0,
                static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                QStringLiteral("[probe] ") + msg,
                QStringLiteral("error"));
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("resume"), false, msg);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::probeReset(bool haltOnReset) {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("reset"));
    params.insert(QStringLiteral("halt_on_reset"), haltOnReset);
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok) {
            const QString msg = err.isEmpty() ? tr("Probe reset failed") : err;
            m_probe.insert(QStringLiteral("error"), msg);
            m_engineLogs->appendEntry(
                0,
                static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                QStringLiteral("[probe] ") + msg,
                QStringLiteral("error"));
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("reset"), false, msg);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::probeFlash(const QString &firmwarePath,
                                     const QString &addressHex,
                                     bool verify,
                                     bool resetAfter,
                                     bool runAfter,
                                     const QString &backend,
                                     const QString &device) {
    if (m_flashing) {
        return;
    }
    if (!m_engine->isRunning()) {
        const QString msg = tr("Backend engine is offline.");
        m_probe.insert(QStringLiteral("error"), msg);
        emit telemetryChanged();
        emit probeActionFinished(QStringLiteral("flash"), false, msg);
        return;
    }

    const QString reqBackend = backend.trimmed().toLower();
    const QString reqDevice = device.trimmed();
    QString reqFw = firmwarePath.trimmed();
    const QUrl fwUrl(reqFw);
    if (fwUrl.isLocalFile()) {
        reqFw = fwUrl.toLocalFile();
    }
    const QString reqAddr = addressHex.trimmed();

    m_flashing = true;
    emit probeFlashingChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("flash"));
    if (!reqFw.isEmpty()) {
        params.insert(QStringLiteral("firmware_path"), reqFw);
    }
    if (!reqAddr.isEmpty()) {
        params.insert(QStringLiteral("address"), reqAddr);
    }
    params.insert(QStringLiteral("verify"), verify);
    params.insert(QStringLiteral("reset_after"), resetAfter);
    params.insert(QStringLiteral("run_after"), runAfter);
    if (!reqBackend.isEmpty()) {
        params.insert(QStringLiteral("backend"), reqBackend);
    }
    if (!reqDevice.isEmpty()) {
        params.insert(QStringLiteral("device"), reqDevice);
    }

    m_engine->sendRequest(
        QStringLiteral("probe"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_flashing = false;
            emit probeFlashingChanged();
            if (ok) {
                const QString fw = res.value(QStringLiteral("firmware_path")).toString();
                const QString fwName = fw.isEmpty() ? tr("firmware") : QFileInfo(fw).fileName();
                const qint64 bytes = res.value(QStringLiteral("bytes_written")).toInteger(0);
                const double dur = res.value(QStringLiteral("duration_s")).toDouble(0.0);
                const double kb = bytes > 0 ? static_cast<double>(bytes) / 1024.0 : 0.0;
                const QString msg = tr("Flashed %1 (%2 KB in %3s)")
                                        .arg(fwName)
                                        .arg(kb, 0, 'f', 1)
                                        .arg(dur, 0, 'f', 2);
                m_probe.insert(QStringLiteral("error"), QString());
                const QString targetElf = fw.isEmpty() ? m_watchedElfPath : fw;
                refreshElfBaseline(targetElf);
                if (m_elfUpdatedNotice) {
                    m_elfUpdatedNotice = false;
                    emit elfUpdatedChanged();
                }
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[flash] ") + msg,
                    QStringLiteral("info"));
                emit telemetryChanged();
                emit probeActionFinished(QStringLiteral("flash"), true, msg);
                refreshSnapshot();
                QTimer::singleShot(600, this, &WorkbenchController::refreshSnapshot);
            } else {
                const QString msg = err.isEmpty() ? tr("Firmware flash failed") : err;
                m_probe.insert(QStringLiteral("error"), msg);
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[flash] ") + msg,
                    QStringLiteral("error"));
                emit telemetryChanged();
                emit probeActionFinished(QStringLiteral("flash"), false, msg);
                refreshSnapshot();
            }
        },
        120000);
}

void WorkbenchController::runBuild(bool clean, bool flashAfter, const QString &target) {
    if (m_building || (flashAfter && m_flashing)) {
        return;
    }
    if (!m_engine->isRunning()) {
        const QString msg = tr("Backend engine is offline.");
        m_lastBuild.insert(QStringLiteral("success"), false);
        m_lastBuild.insert(QStringLiteral("message"), msg);
        emit buildStateChanged();
        emit buildFinished(false, msg);
        return;
    }

    m_building = true;
    if (flashAfter) {
        m_flashing = true;
        emit probeFlashingChanged();
    }
    emit buildStateChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"),
                  flashAfter ? QStringLiteral("build_and_flash") : QStringLiteral("run"));
    params.insert(QStringLiteral("clean"), clean);
    if (!target.trimmed().isEmpty()) {
        params.insert(QStringLiteral("target"), target.trimmed());
    }
    if (flashAfter) {
        if (m_settings && !m_settings->probeBackend().isEmpty()) {
            params.insert(QStringLiteral("backend"), m_settings->probeBackend());
        }
        const QString dev = m_target.value(QStringLiteral("device")).toString();
        if (!dev.isEmpty()) {
            params.insert(QStringLiteral("device"), dev);
        }
        params.insert(QStringLiteral("verify"), true);
        params.insert(QStringLiteral("reset_after"), true);
        params.insert(QStringLiteral("run_after"), true);
    }

    m_engine->sendRequest(
        QStringLiteral("build"),
        params,
        [this, flashAfter](bool ok, const QJsonObject &res, const QString &err) {
            m_building = false;
            if (flashAfter) {
                m_flashing = false;
                emit probeFlashingChanged();
            }

            if (ok) {
                m_lastBuild = res.toVariantMap();
                const bool buildOk = res.value(QStringLiteral("success")).toBool(false);
                const double dur = res.value(QStringLiteral("duration_s")).toDouble(0.0);
                const int errCount = res.value(QStringLiteral("total_errors")).toInt(0);
                const int warnCount = res.value(QStringLiteral("total_warnings")).toInt(0);
                QString summary;
                if (buildOk) {
                    if (flashAfter && res.contains(QStringLiteral("flash"))) {
                        const QJsonObject fl = res.value(QStringLiteral("flash")).toObject();
                        const QString fw = fl.value(QStringLiteral("firmware_path")).toString();
                        const QString fwName = fw.isEmpty() ? tr("firmware") : QFileInfo(fw).fileName();
                        summary = tr("Built & flashed %1 (%2s)")
                                      .arg(fwName)
                                      .arg(dur, 0, 'f', 1);
                    } else {
                        summary = tr("Build succeeded in %1s (%2 warnings)")
                                      .arg(dur, 0, 'f', 1)
                                      .arg(warnCount);
                    }
                } else {
                    const QString note = res.value(QStringLiteral("message")).toString();
                    summary = !note.isEmpty()
                                  ? note
                                  : tr("Build failed (%1 errors, %2 warnings)")
                                        .arg(errCount)
                                        .arg(warnCount);
                }

                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[build] ") + summary,
                    buildOk ? QStringLiteral("info") : QStringLiteral("error"));

                const QString curElf = m_target.value(QStringLiteral("elfPath")).toString();
                if (buildOk) {
                    refreshElfBaseline(curElf);
                    if (flashAfter) {
                        if (m_elfUpdatedNotice) {
                            m_elfUpdatedNotice = false;
                            emit elfUpdatedChanged();
                        }
                    } else if (!curElf.isEmpty() && QFileInfo::exists(curElf)) {
                        m_elfUpdatedNotice = true;
                        m_elfUpdatedPath = curElf;
                        emit elfUpdatedChanged();
                    }
                    refreshFootprint();
                    refreshSnapshot();
                    if (flashAfter) {
                        QTimer::singleShot(600, this, &WorkbenchController::refreshSnapshot);
                    }
                }
                emit buildStateChanged();
                emit buildFinished(buildOk, summary);
            } else {
                const QString msg = err.isEmpty() ? tr("Build request failed") : err;
                m_lastBuild.insert(QStringLiteral("success"), false);
                m_lastBuild.insert(QStringLiteral("message"), msg);
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[build] ") + msg,
                    QStringLiteral("error"));
                emit buildStateChanged();
                emit buildFinished(false, msg);
            }
        },
        300000);
}

void WorkbenchController::refreshFootprint() {
    if (m_footprintLoading) {
        return;
    }
    if (m_demoMode) {
        emit footprintChanged();
        return;
    }
    if (!m_engine->isRunning()) {
        return;
    }
    m_footprintLoading = true;
    emit footprintChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("footprint"));
    params.insert(QStringLiteral("top_n"), 12);

    m_engine->sendRequest(
        QStringLiteral("build"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_footprintLoading = false;
            if (ok) {
                m_footprint = res.toVariantMap();
            } else if (!err.isEmpty()) {
                QVariantMap errMap;
                errMap.insert(QStringLiteral("error"), err);
                m_footprint = errMap;
            }
            emit footprintChanged();
        },
        30000);
}

void WorkbenchController::dismissElfNotice() {
    if (!m_elfUpdatedNotice) {
        return;
    }
    m_elfUpdatedNotice = false;
    emit elfUpdatedChanged();
}

void WorkbenchController::refreshElfBaseline(const QString &elfPath) {
    const QString cleaned = elfPath.trimmed();
    if (cleaned.isEmpty()) {
        m_lastKnownElfMtimeMs = -1;
        m_lastKnownElfSize = -1;
        return;
    }
    const QFileInfo fi(cleaned);
    if (fi.exists() && fi.isFile()) {
        m_lastKnownElfMtimeMs = fi.lastModified().toMSecsSinceEpoch();
        m_lastKnownElfSize = fi.size();
    } else {
        m_lastKnownElfMtimeMs = -1;
        m_lastKnownElfSize = -1;
    }
}

void WorkbenchController::syncElfWatcher(const QString &elfPath) {
    const QString cleaned = elfPath.trimmed();
    if (cleaned == m_watchedElfPath) {
        if (!cleaned.isEmpty() && QFileInfo::exists(cleaned) && !m_elfWatcher->files().contains(cleaned)) {
            m_elfWatcher->addPath(cleaned);
        }
        return;
    }

    const QStringList oldFiles = m_elfWatcher->files();
    if (!oldFiles.isEmpty()) {
        m_elfWatcher->removePaths(oldFiles);
    }
    const QStringList oldDirs = m_elfWatcher->directories();
    if (!oldDirs.isEmpty()) {
        m_elfWatcher->removePaths(oldDirs);
    }

    m_watchedElfPath = cleaned;
    refreshElfBaseline(cleaned);

    if (cleaned.isEmpty()) {
        return;
    }

    const QFileInfo fi(cleaned);
    const QString parentDir = fi.absolutePath();
    if (!parentDir.isEmpty() && QFileInfo::exists(parentDir)) {
        m_elfWatcher->addPath(parentDir);
    }
    if (fi.exists() && fi.isFile()) {
        m_elfWatcher->addPath(cleaned);
        if (m_footprint.isEmpty() && m_engine->isRunning()) {
            refreshFootprint();
        }
    }
}

void WorkbenchController::checkElfWatchedChange() {
    if (m_watchedElfPath.isEmpty()) {
        return;
    }
    const QFileInfo fi(m_watchedElfPath);
    if (!fi.exists() || !fi.isFile()) {
        return;
    }
    if (!m_elfWatcher->files().contains(m_watchedElfPath)) {
        m_elfWatcher->addPath(m_watchedElfPath);
    }

    const qint64 curMtime = fi.lastModified().toMSecsSinceEpoch();
    const qint64 curSize = fi.size();
    if (curMtime == m_lastKnownElfMtimeMs && curSize == m_lastKnownElfSize) {
        return;
    }

    m_lastKnownElfMtimeMs = curMtime;
    m_lastKnownElfSize = curSize;

    if (m_flashing || m_building) {
        return;
    }

    m_elfUpdatedPath = m_watchedElfPath;
    m_elfUpdatedNotice = true;
    emit elfUpdatedChanged();
    emit elfArtifactUpdated(m_watchedElfPath);
    refreshFootprint();
    refreshSnapshot();
}

void WorkbenchController::runCrashDiagnosis(bool keepHalted) {
    if (m_crashLoading) {
        return;
    }
    if (m_demoMode) {
        emit crashReportChanged();
        return;
    }
    if (!m_engine->isRunning()) {
        const QString msg = tr("Backend engine is offline.");
        m_crashReport = QVariantMap{{QStringLiteral("error"), msg}};
        emit crashReportChanged();
        emit diagnoseFinished(QStringLiteral("crash"), false, msg);
        return;
    }

    m_crashLoading = true;
    emit crashReportChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("crash"));
    params.insert(QStringLiteral("keep_halted"), keepHalted);
    if (m_settings && !m_settings->probeBackend().isEmpty()) {
        params.insert(QStringLiteral("backend"), m_settings->probeBackend());
    }
    const QString dev = m_target.value(QStringLiteral("device")).toString();
    if (!dev.isEmpty()) {
        params.insert(QStringLiteral("device"), dev);
    }

    m_engine->sendRequest(
        QStringLiteral("diagnose"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_crashLoading = false;
            if (ok) {
                m_crashReport = res.toVariantMap();
                const QString summary = res.value(QStringLiteral("summary")).toString();
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[crash] ") + (summary.isEmpty() ? tr("Crash diagnosis completed") : summary),
                    res.value(QStringLiteral("fault_detected")).toBool() ? QStringLiteral("warn") : QStringLiteral("info"));
                emit crashReportChanged();
                emit diagnoseFinished(QStringLiteral("crash"), true,
                                      summary.isEmpty() ? tr("Crash diagnosis completed") : summary);
                refreshSnapshot();
            } else {
                const QString msg = err.isEmpty() ? tr("Crash diagnosis failed") : err;
                m_crashReport = QVariantMap{{QStringLiteral("error"), msg}};
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[crash] ") + msg,
                    QStringLiteral("error"));
                emit crashReportChanged();
                emit diagnoseFinished(QStringLiteral("crash"), false, msg);
            }
        },
        30000);
}

void WorkbenchController::loadSvdPeripherals() {
    if (m_svdLoading || m_demoMode || !m_engine->isRunning()) {
        return;
    }
    m_svdLoading = true;
    emit svdDataChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("svd_peripherals"));

    m_engine->sendRequest(
        QStringLiteral("diagnose"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_svdLoading = false;
            if (ok) {
                m_svdPeripherals = res.toVariantMap();
            } else {
                m_svdPeripherals = QVariantMap{{QStringLiteral("error"), err.isEmpty() ? tr("Failed to load SVD") : err}};
            }
            emit svdDataChanged();
        },
        30000);
}

void WorkbenchController::readSvdPeripheral(const QString &peripheralName) {
    const QString clean = peripheralName.trimmed();
    if (clean.isEmpty() || m_svdLoading) {
        return;
    }
    if (m_demoMode) {
        emit svdDataChanged();
        return;
    }
    if (!m_engine->isRunning()) {
        const QString msg = tr("Backend engine is offline.");
        m_svdRegisters = QVariantMap{{QStringLiteral("error"), msg}};
        emit svdDataChanged();
        emit diagnoseFinished(QStringLiteral("svd_read"), false, msg);
        return;
    }

    m_svdLoading = true;
    emit svdDataChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("svd_read"));
    params.insert(QStringLiteral("peripheral"), clean);
    if (m_settings && !m_settings->probeBackend().isEmpty()) {
        params.insert(QStringLiteral("backend"), m_settings->probeBackend());
    }
    const QString dev = m_target.value(QStringLiteral("device")).toString();
    if (!dev.isEmpty()) {
        params.insert(QStringLiteral("device"), dev);
    }

    m_engine->sendRequest(
        QStringLiteral("diagnose"),
        params,
        [this, clean](bool ok, const QJsonObject &res, const QString &err) {
            m_svdLoading = false;
            if (ok) {
                m_svdRegisters = res.toVariantMap();
                emit svdDataChanged();
            } else {
                const QString msg = err.isEmpty() ? tr("Failed to read %1").arg(clean) : err;
                m_svdRegisters = QVariantMap{{QStringLiteral("error"), msg}, {QStringLiteral("peripheral"), clean}};
                emit svdDataChanged();
                emit diagnoseFinished(QStringLiteral("svd_read"), false, msg);
            }
        },
        30000);
}

void WorkbenchController::runPeripheralDoctor(const QString &peripheralName) {
    const QString clean = peripheralName.trimmed();
    if (clean.isEmpty() || m_doctorLoading) {
        return;
    }
    if (m_demoMode) {
        emit doctorReportChanged();
        return;
    }
    if (!m_engine->isRunning()) {
        const QString msg = tr("Backend engine is offline.");
        m_peripheralDiagnosis = QVariantMap{{QStringLiteral("error"), msg}};
        emit doctorReportChanged();
        emit diagnoseFinished(QStringLiteral("peripheral_doctor"), false, msg);
        return;
    }

    m_doctorLoading = true;
    emit doctorReportChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("peripheral_doctor"));
    params.insert(QStringLiteral("peripheral"), clean);
    if (m_settings && !m_settings->probeBackend().isEmpty()) {
        params.insert(QStringLiteral("backend"), m_settings->probeBackend());
    }
    const QString dev = m_target.value(QStringLiteral("device")).toString();
    if (!dev.isEmpty()) {
        params.insert(QStringLiteral("device"), dev);
    }

    m_engine->sendRequest(
        QStringLiteral("diagnose"),
        params,
        [this, clean](bool ok, const QJsonObject &res, const QString &err) {
            m_doctorLoading = false;
            if (ok) {
                m_peripheralDiagnosis = res.toVariantMap();
                const QString summary = res.value(QStringLiteral("summary")).toString();
                m_engineLogs->appendEntry(
                    0,
                    static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                    QStringLiteral("[doctor] ") + (summary.isEmpty() ? clean : summary),
                    res.value(QStringLiteral("healthy")).toBool() ? QStringLiteral("info") : QStringLiteral("warn"));
                emit doctorReportChanged();
                emit diagnoseFinished(QStringLiteral("peripheral_doctor"), true,
                                      summary.isEmpty() ? tr("Checked %1").arg(clean) : summary);
            } else {
                const QString msg = err.isEmpty() ? tr("Peripheral doctor failed") : err;
                m_peripheralDiagnosis = QVariantMap{{QStringLiteral("error"), msg}, {QStringLiteral("peripheral"), clean}};
                emit doctorReportChanged();
                emit diagnoseFinished(QStringLiteral("peripheral_doctor"), false, msg);
            }
        },
        30000);
}

void WorkbenchController::discoverProbes() {
    if (m_demoMode || !m_engine->isRunning()) {
        emit discoveredProbesChanged();
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("discover"));
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (!ok) {
            return;
        }
        QVariantList list;
        const QJsonArray arr = res.value(QStringLiteral("probes")).toArray();
        list.reserve(arr.size());
        for (const QJsonValue &v : arr) {
            if (v.isObject()) {
                list.append(v.toObject().toVariantMap());
            }
        }
        m_discoveredProbes = list;
        emit discoveredProbesChanged();
    });
}

void WorkbenchController::runTraceMeasureCycles(double durationMs, int coreHz) {
    if (m_traceLoading) {
        return;
    }
    if (m_demoMode) {
        emit traceDataChanged();
        emit traceActionFinished(QStringLiteral("measure_cycles"), true, tr("Cycle measurement updated (demo)"));
        return;
    }
    if (!m_engine->isRunning()) {
        const QString msg = tr("Backend engine is offline.");
        emit traceActionFinished(QStringLiteral("measure_cycles"), false, msg);
        return;
    }
    m_traceLoading = true;
    emit traceDataChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("measure_cycles"));
    params.insert(QStringLiteral("duration_ms"), durationMs > 0 ? durationMs : 50.0);
    if (coreHz > 0) {
        params.insert(QStringLiteral("core_hz"), coreHz);
    }
    if (m_settings && !m_settings->probeBackend().isEmpty()) {
        params.insert(QStringLiteral("backend"), m_settings->probeBackend());
    }
    const QString dev = m_target.value(QStringLiteral("device")).toString();
    if (!dev.isEmpty()) {
        params.insert(QStringLiteral("device"), dev);
    }

    m_engine->sendRequest(
        QStringLiteral("trace"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_traceLoading = false;
            if (ok) {
                m_cycleReport = res.toVariantMap();
                emit traceDataChanged();
                const QString summary = res.value(QStringLiteral("summary")).toString();
                emit traceActionFinished(QStringLiteral("measure_cycles"), true,
                                         summary.isEmpty() ? tr("DWT cycle measurement complete") : summary);
            } else {
                const QString msg = err.isEmpty() ? tr("DWT cycle measurement failed") : err;
                m_cycleReport = QVariantMap{{QStringLiteral("error"), msg}};
                emit traceDataChanged();
                emit traceActionFinished(QStringLiteral("measure_cycles"), false, msg);
            }
        },
        30000);
}

void WorkbenchController::runTraceProfilePc(int samples, double intervalMs) {
    if (m_traceLoading) {
        return;
    }
    if (m_demoMode) {
        emit traceDataChanged();
        emit traceActionFinished(QStringLiteral("profile_pc"), true, tr("PC hotspot profiling complete (demo)"));
        return;
    }
    if (!m_engine->isRunning()) {
        emit traceActionFinished(QStringLiteral("profile_pc"), false, tr("Backend engine is offline."));
        return;
    }
    m_traceLoading = true;
    emit traceDataChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("profile_pc"));
    params.insert(QStringLiteral("samples"), qBound(1, samples, 1000));
    params.insert(QStringLiteral("interval_ms"), qMax(0.0, intervalMs));
    if (m_settings && !m_settings->probeBackend().isEmpty()) {
        params.insert(QStringLiteral("backend"), m_settings->probeBackend());
    }
    const QString dev = m_target.value(QStringLiteral("device")).toString();
    if (!dev.isEmpty()) {
        params.insert(QStringLiteral("device"), dev);
    }

    m_engine->sendRequest(
        QStringLiteral("trace"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_traceLoading = false;
            if (ok) {
                m_pcProfileReport = res.toVariantMap();
                emit traceDataChanged();
                const QString summary = res.value(QStringLiteral("summary")).toString();
                emit traceActionFinished(QStringLiteral("profile_pc"), true,
                                         summary.isEmpty() ? tr("PC hotspot sampling complete") : summary);
            } else {
                const QString msg = err.isEmpty() ? tr("PC sampling failed") : err;
                m_pcProfileReport = QVariantMap{{QStringLiteral("error"), msg}};
                emit traceDataChanged();
                emit traceActionFinished(QStringLiteral("profile_pc"), false, msg);
            }
        },
        45000);
}

void WorkbenchController::refreshTraceWatchpoints() {
    if (m_demoMode) {
        emit traceDataChanged();
        return;
    }
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("list_watchpoints"));
    if (m_settings && !m_settings->probeBackend().isEmpty()) {
        params.insert(QStringLiteral("backend"), m_settings->probeBackend());
    }
    m_engine->sendRequest(QStringLiteral("trace"), params, [this](bool ok, const QJsonObject &res, const QString &err) {
        if (ok) {
            m_watchpointReport = res.toVariantMap();
        } else {
            m_watchpointReport = QVariantMap{{QStringLiteral("error"), err}};
        }
        emit traceDataChanged();
    });
}

void WorkbenchController::setTraceWatchpoint(const QString &target, const QString &access, int sizeBytes) {
    const QString cleanTarget = target.trimmed();
    if (cleanTarget.isEmpty() || m_traceLoading) {
        return;
    }
    if (m_demoMode) {
        emit traceActionFinished(QStringLiteral("set_watchpoint"), true, tr("Watchpoint set on %1 (demo)").arg(cleanTarget));
        return;
    }
    if (!m_engine->isRunning()) {
        emit traceActionFinished(QStringLiteral("set_watchpoint"), false, tr("Backend engine is offline."));
        return;
    }
    m_traceLoading = true;
    emit traceDataChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("set_watchpoint"));
    params.insert(QStringLiteral("target"), cleanTarget);
    params.insert(QStringLiteral("access"), access.trimmed().isEmpty() ? QStringLiteral("write") : access.trimmed().toLower());
    if (sizeBytes > 0) {
        params.insert(QStringLiteral("size_bytes"), sizeBytes);
    }
    m_engine->sendRequest(QStringLiteral("trace"), params, [this, cleanTarget](bool ok, const QJsonObject &res, const QString &err) {
        m_traceLoading = false;
        emit traceDataChanged();
        if (ok) {
            emit traceActionFinished(
                QStringLiteral("set_watchpoint"), true,
                tr("Watchpoint slot #%1 armed on %2").arg(res.value(QStringLiteral("slot")).toInt(0)).arg(cleanTarget));
            refreshTraceWatchpoints();
        } else {
            emit traceActionFinished(QStringLiteral("set_watchpoint"), false,
                                     err.isEmpty() ? tr("Failed to set watchpoint") : err);
        }
    });
}

void WorkbenchController::clearTraceWatchpoints(int slot) {
    if (m_traceLoading) {
        return;
    }
    if (m_demoMode) {
        emit traceActionFinished(QStringLiteral("clear_watchpoints"), true, tr("Cleared DWT watchpoint(s) (demo)"));
        return;
    }
    if (!m_engine->isRunning()) {
        emit traceActionFinished(QStringLiteral("clear_watchpoints"), false, tr("Backend engine is offline."));
        return;
    }
    m_traceLoading = true;
    emit traceDataChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("clear_watchpoints"));
    if (slot >= 0) {
        params.insert(QStringLiteral("slot"), slot);
    }
    m_engine->sendRequest(QStringLiteral("trace"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        m_traceLoading = false;
        emit traceDataChanged();
        if (ok) {
            emit traceActionFinished(QStringLiteral("clear_watchpoints"), true, tr("Cleared hardware watchpoints"));
            refreshTraceWatchpoints();
        } else {
            emit traceActionFinished(QStringLiteral("clear_watchpoints"), false,
                                     err.isEmpty() ? tr("Failed to clear watchpoints") : err);
        }
    });
}

void WorkbenchController::analyzeLogicCsv(const QString &pathOrUrl, double timeUnitS) {
    QString clean = pathOrUrl.trimmed();
    const QUrl url(clean);
    if (url.isLocalFile()) {
        clean = url.toLocalFile();
    }
    if (clean.isEmpty() || m_logicLoading) {
        return;
    }
    if (m_demoMode) {
        emit logicReportChanged();
        emit logicActionFinished(true, tr("CSV waveform analyzed (demo)"));
        return;
    }
    if (!m_engine->isRunning()) {
        emit logicActionFinished(false, tr("Backend engine is offline."));
        return;
    }
    m_logicLoading = true;
    emit logicReportChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("analyze_csv"));
    params.insert(QStringLiteral("csv_path"), clean);
    params.insert(QStringLiteral("time_unit_s"), timeUnitS > 0 ? timeUnitS : 1.0);
    m_engine->sendRequest(
        QStringLiteral("logic"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_logicLoading = false;
            if (ok) {
                m_logicReport = res.toVariantMap();
                emit logicReportChanged();
                emit logicActionFinished(true, tr("Digital CSV analysis complete"));
            } else {
                const QString msg = err.isEmpty() ? tr("CSV waveform analysis failed") : err;
                m_logicReport = QVariantMap{{QStringLiteral("error"), msg}};
                emit logicReportChanged();
                emit logicActionFinished(false, msg);
            }
        },
        30000);
}

void WorkbenchController::decodeLogicSigrok(const QString &inputOrDriver,
                                            bool isDriver,
                                            const QString &protocol,
                                            const QString &channels,
                                            const QString &samplerate) {
    QString target = inputOrDriver.trimmed();
    if (!isDriver) {
        const QUrl url(target);
        if (url.isLocalFile()) {
            target = url.toLocalFile();
        }
    }
    if (target.isEmpty() || m_logicLoading) {
        return;
    }
    if (m_demoMode) {
        emit logicReportChanged();
        emit logicActionFinished(true, tr("Protocol decode complete (demo)"));
        return;
    }
    if (!m_engine->isRunning()) {
        emit logicActionFinished(false, tr("Backend engine is offline."));
        return;
    }
    m_logicLoading = true;
    emit logicReportChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("decode_sigrok"));
    params.insert(isDriver ? QStringLiteral("driver") : QStringLiteral("input_file"), target);
    if (!protocol.trimmed().isEmpty()) {
        params.insert(QStringLiteral("protocol"), protocol.trimmed());
    }
    if (!channels.trimmed().isEmpty()) {
        params.insert(QStringLiteral("channels"), channels.trimmed());
    }
    if (!samplerate.trimmed().isEmpty()) {
        params.insert(QStringLiteral("samplerate"), samplerate.trimmed());
    }
    m_engine->sendRequest(
        QStringLiteral("logic"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_logicLoading = false;
            if (ok) {
                m_logicReport = res.toVariantMap();
                emit logicReportChanged();
                const int cnt = res.value(QStringLiteral("annotation_count")).toInt(0);
                emit logicActionFinished(true, tr("Decoded %1 protocol annotation(s)").arg(cnt));
            } else {
                const QString msg = err.isEmpty() ? tr("sigrok decode failed") : err;
                m_logicReport = QVariantMap{{QStringLiteral("error"), msg}};
                emit logicReportChanged();
                emit logicActionFinished(false, msg);
            }
        },
        30000);
}

void WorkbenchController::listHilSuites() {
    if (m_demoMode || !m_engine->isRunning()) {
        emit hilDataChanged();
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("list_suites"));
    m_engine->sendRequest(QStringLiteral("hil"), params, [this](bool ok, const QJsonObject &res, const QString &) {
        if (!ok) {
            return;
        }
        QVariantList suites;
        const QJsonArray arr = res.value(QStringLiteral("suites")).toArray();
        suites.reserve(arr.size());
        for (const QJsonValue &v : arr) {
            if (v.isObject()) {
                suites.append(v.toObject().toVariantMap());
            }
        }
        m_hilSuites = suites;
        emit hilDataChanged();
    });
}

void WorkbenchController::runHilSuite(const QString &specPath, bool confirmed) {
    QString clean = specPath.trimmed();
    const QUrl url(clean);
    if (url.isLocalFile()) {
        clean = url.toLocalFile();
    }
    if (clean.isEmpty() || m_hilLoading) {
        return;
    }
    if (m_demoMode) {
        emit hilDataChanged();
        emit hilActionFinished(true, tr("HIL suite finished (demo)"));
        return;
    }
    if (!m_engine->isRunning()) {
        emit hilActionFinished(false, tr("Backend engine is offline."));
        return;
    }
    m_hilLoading = true;
    emit hilDataChanged();

    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("run"));
    params.insert(QStringLiteral("spec_path"), clean);
    params.insert(QStringLiteral("confirmed"), confirmed);
    m_engine->sendRequest(
        QStringLiteral("hil"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            m_hilLoading = false;
            if (ok) {
                m_hilReport = res.toVariantMap();
                emit hilDataChanged();
                const bool passed = res.value(QStringLiteral("passed")).toBool(false);
                const int passCnt = res.value(QStringLiteral("passed_tests")).toInt(0);
                const int totCnt = res.value(QStringLiteral("total_tests")).toInt(0);
                emit hilActionFinished(
                    passed,
                    tr("HIL %1: %2/%3 passed").arg(passed ? QStringLiteral("PASS") : QStringLiteral("FAIL")).arg(passCnt).arg(totCnt));
            } else {
                const QString msg = err.isEmpty() ? tr("HIL execution failed") : err;
                m_hilReport = QVariantMap{{QStringLiteral("error"), msg}};
                emit hilDataChanged();
                emit hilActionFinished(false, msg);
            }
        },
        60000);
}

void WorkbenchController::rttStart(int channel) {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("rtt_start"));
    params.insert(QStringLiteral("channel"), channel);
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok && !err.isEmpty()) {
            m_rtt.insert(QStringLiteral("lastError"), err);
            m_engineLogs->appendEntry(
                0,
                static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                QStringLiteral("[rtt] ") + err,
                QStringLiteral("error"));
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("rtt_start"), false, err);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::rttStop() {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("rtt_stop"));
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok && !err.isEmpty()) {
            m_rtt.insert(QStringLiteral("lastError"), err);
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("rtt_stop"), false, err);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::rttWrite(const QString &text, bool hexMode, bool appendCrlf) {
    if (!m_engine->isRunning() || text.isEmpty()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("rtt_write"));
    params.insert(QStringLiteral("command"), text);
    params.insert(QStringLiteral("hex_mode"), hexMode);
    params.insert(QStringLiteral("append_crlf"), appendCrlf);
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok && !err.isEmpty()) {
            emit probeActionFinished(QStringLiteral("rtt_write"), false, err);
        }
    });
}

void WorkbenchController::uartStart(const QString &port, int baudrate) {
    if (!m_engine->isRunning()) {
        return;
    }
    if (m_settings) {
        if (!port.trimmed().isEmpty()) {
            m_settings->setUartPort(port.trimmed());
        }
        m_settings->setUartBaudrate(baudrate);
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("uart_start"));
    if (!port.trimmed().isEmpty()) {
        params.insert(QStringLiteral("port"), port.trimmed());
    }
    params.insert(QStringLiteral("baudrate"), baudrate);
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok && !err.isEmpty()) {
            m_uart.insert(QStringLiteral("lastError"), err);
            m_engineLogs->appendEntry(
                0,
                static_cast<double>(QDateTime::currentMSecsSinceEpoch()) / 1000.0,
                QStringLiteral("[uart] ") + err,
                QStringLiteral("error"));
            emit telemetryChanged();
            emit probeActionFinished(QStringLiteral("uart_start"), false, err);
        }
        refreshSnapshot();
    });
}

void WorkbenchController::uartStop() {
    if (!m_engine->isRunning()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("uart_stop"));
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool, const QJsonObject &, const QString &) {
        refreshSnapshot();
    });
}

void WorkbenchController::uartWrite(const QString &text, bool hexMode, bool appendCrlf) {
    if (!m_engine->isRunning() || text.isEmpty()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("uart_write"));
    params.insert(QStringLiteral("command"), text);
    params.insert(QStringLiteral("hex_mode"), hexMode);
    params.insert(QStringLiteral("append_crlf"), appendCrlf);
    m_engine->sendRequest(QStringLiteral("probe"), params, [this](bool ok, const QJsonObject &, const QString &err) {
        if (!ok && !err.isEmpty()) {
            emit probeActionFinished(QStringLiteral("uart_write"), false, err);
        }
    });
}

void WorkbenchController::clearRttLogs() {
    m_rttLogs->clear();
}

void WorkbenchController::clearUartLogs() {
    m_uartLogs->clear();
}

void WorkbenchController::clearEngineLogs() {
    m_engineLogs->clear();
}

void WorkbenchController::applyModelConfig(const QString &provider,
                                           const QString &model,
                                           const QString &baseUrl,
                                           const QString &apiKey,
                                           bool saveUserConfig,
                                           const QString &apiFormat,
                                           const QString &extraHeaders,
                                           const QString &reasoningEffort,
                                           int thinkingBudget) {
    const QString cleanProv = provider.trimmed().isEmpty() ? QStringLiteral("openai") : provider.trimmed();
    const QString cleanModel = model.trimmed();
    const QString cleanUrl = baseUrl.trimmed();
    const QString cleanKey = apiKey.trimmed();
    const QString cleanFmt = normalizeApiFormat(apiFormat);
    const QString cleanHeaders = extraHeaders.trimmed();
    const QString effEffort = reasoningEffort.trimmed().isEmpty()
        ? (m_settings ? m_settings->reasoningEffort() : m_reasoningEffort)
        : AppSettings::normalizeReasoningEffort(reasoningEffort);
    const int effBudget = thinkingBudget >= 0
        ? qBound(0, thinkingBudget, 65536)
        : (m_settings ? m_settings->thinkingBudget() : m_thinkingBudget);

    if (m_settings) {
        m_settings->setProvider(cleanProv);
        m_settings->setModel(cleanModel);
        m_settings->setBaseUrl(cleanUrl);
        m_settings->setApiFormat(cleanFmt);
        m_settings->setReasoningEffort(effEffort);
        m_settings->setThinkingBudget(effBudget);
        m_settings->setExtraHeaders(cleanHeaders);
        m_settings->setRememberKey(saveUserConfig);
        m_settings->setApiKey(cleanKey);
        m_settings->setMockLlm(cleanProv == QStringLiteral("mock"));
    }

    m_provider = cleanProv;
    m_model = cleanModel;
    m_apiFormat = cleanFmt;
    m_reasoningEffort = effEffort;
    m_thinkingBudget = effBudget;
    m_baseUrl = cleanUrl;
    emit configChanged();

    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("provider"), cleanProv);
        params.insert(QStringLiteral("api_format"), cleanFmt);
        params.insert(QStringLiteral("reasoning_effort"), effEffort);
        params.insert(QStringLiteral("thinking_budget"), effBudget);
        if (!cleanModel.isEmpty()) {
            params.insert(QStringLiteral("model"), cleanModel);
        }
        if (!cleanUrl.isEmpty()) {
            params.insert(QStringLiteral("base_url"), cleanUrl);
        }
        if (!cleanKey.isEmpty()) {
            params.insert(QStringLiteral("api_key"), cleanKey);
        }
        params.insert(QStringLiteral("extra_headers"), cleanHeaders);
        params.insert(QStringLiteral("mock_llm"), cleanProv == QStringLiteral("mock"));
        params.insert(QStringLiteral("save_user_config"), saveUserConfig);
        params.insert(QStringLiteral("cancel_active"), true);
        m_engine->sendRequest(QStringLiteral("configure"), params, [this](bool ok, const QJsonObject &res, const QString &err) {
            if (ok) {
                m_provider = res.value(QStringLiteral("provider")).toString(m_provider);
                m_model = res.value(QStringLiteral("model")).toString(m_model);
                m_apiFormat = res.value(QStringLiteral("api_format")).toString(m_apiFormat);
                if (res.contains(QStringLiteral("reasoning_effort"))) {
                    m_reasoningEffort = AppSettings::normalizeReasoningEffort(
                        res.value(QStringLiteral("reasoning_effort")).toString());
                }
                if (res.contains(QStringLiteral("thinking_budget"))) {
                    m_thinkingBudget = qBound(0, res.value(QStringLiteral("thinking_budget")).toInt(m_thinkingBudget), 65536);
                }
                m_baseUrl = res.value(QStringLiteral("base_url")).toString(m_baseUrl);
                m_llmConfigured = res.value(QStringLiteral("llm_configured")).toBool(true);
                m_llmConfigError = res.value(QStringLiteral("llm_error")).toString();
                emit configChanged();
                emit modelConfigApplied(true, QString());
            } else {
                emit modelConfigApplied(false, err.isEmpty() ? tr("Failed to apply model configuration") : err);
            }
        });
    } else {
        m_llmConfigured = true;
        m_llmConfigError.clear();
        emit configChanged();
        emit modelConfigApplied(true, QString());
    }
}

void WorkbenchController::setReasoningEffort(const QString &effort, int thinkingBudget) {
    const QString normEffort = AppSettings::normalizeReasoningEffort(effort);
    const int nextBudget = thinkingBudget >= 0 ? qBound(0, thinkingBudget, 65536) : m_thinkingBudget;
    if (m_settings) {
        m_settings->setReasoningEffort(normEffort);
        if (thinkingBudget >= 0) {
            m_settings->setThinkingBudget(nextBudget);
        }
    }
    m_reasoningEffort = normEffort;
    if (thinkingBudget >= 0) {
        m_thinkingBudget = nextBudget;
    }
    emit configChanged();

    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("reasoning_effort"), normEffort);
        if (thinkingBudget >= 0) {
            params.insert(QStringLiteral("thinking_budget"), nextBudget);
        }
        if (m_settings && m_settings->rememberKey()) {
            params.insert(QStringLiteral("save_user_config"), true);
        }
        m_engine->sendRequest(QStringLiteral("configure"), params, [this](bool ok, const QJsonObject &res, const QString &) {
            if (ok) {
                if (res.contains(QStringLiteral("reasoning_effort"))) {
                    m_reasoningEffort = AppSettings::normalizeReasoningEffort(
                        res.value(QStringLiteral("reasoning_effort")).toString());
                }
                if (res.contains(QStringLiteral("thinking_budget"))) {
                    m_thinkingBudget = qBound(0, res.value(QStringLiteral("thinking_budget")).toInt(m_thinkingBudget), 65536);
                }
                emit configChanged();
            }
        });
    }
}

void WorkbenchController::signInAccount(const QString &email,
                                        const QString &gatewayUrl,
                                        const QString &accessToken,
                                        const QString &model,
                                        const QString &apiFormat) {
    const QString cleanEmail = email.trimmed();
    const QString cleanUrl = gatewayUrl.trimmed();
    const QString cleanToken = accessToken.trimmed();
    const QString cleanModel = model.trimmed();
    const QString cleanFmt = normalizeApiFormat(apiFormat);

    if (cleanEmail.isEmpty() || !cleanEmail.contains(QLatin1Char('@'))) {
        emit modelConfigApplied(false, tr("Please enter a valid account email."));
        return;
    }
    const QUrl parsedUrl(cleanUrl);
    if (!parsedUrl.isValid() ||
        (parsedUrl.scheme() != QStringLiteral("http") && parsedUrl.scheme() != QStringLiteral("https")) ||
        parsedUrl.host().isEmpty()) {
        emit modelConfigApplied(false, tr("Please enter a valid http(s):// account gateway URL."));
        return;
    }
    if (cleanToken.isEmpty()) {
        emit modelConfigApplied(false, tr("Please enter your account access token."));
        return;
    }

    if (m_settings) {
        m_settings->setAccountEmail(cleanEmail);
        m_settings->setAccountGatewayUrl(cleanUrl);
    }
    applyModelConfig(QStringLiteral("custom"), cleanModel, cleanUrl, cleanToken, true, cleanFmt, QString());
}

void WorkbenchController::signOutAccount() {
    if (m_settings) {
        m_settings->clearAccount();
        m_settings->setApiKey(QString());
        m_settings->setExtraHeaders(QString());
    }
    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("clear_llm"), true);
        m_engine->sendRequest(QStringLiteral("configure"), params, [this](bool ok, const QJsonObject &res, const QString &) {
            if (ok) {
                m_provider = res.value(QStringLiteral("provider")).toString(QStringLiteral("unconfigured"));
                m_model = res.value(QStringLiteral("model")).toString();
                m_llmConfigured = res.value(QStringLiteral("llm_configured")).toBool(false);
                m_llmConfigError = res.value(QStringLiteral("llm_error")).toString();
                emit configChanged();
            }
        });
    } else {
        m_llmConfigured = false;
        m_llmConfigError = tr("Signed out; connect an API key or sign in to continue.");
        emit configChanged();
    }
}

void WorkbenchController::testModelConnection(const QString &provider,
                                              const QString &model,
                                              const QString &baseUrl,
                                              const QString &apiKey,
                                              const QString &apiFormat,
                                              const QString &extraHeaders) {
    if (!m_settings) {
        return;
    }
    m_settings->setTestingConnection(true);
    if (!m_engine->isRunning()) {
        m_settings->setConnectionTestResult(false, tr("Engine is offline."));
        return;
    }

    const QString cleanFmt = normalizeApiFormat(apiFormat);

    QJsonObject params;
    params.insert(QStringLiteral("provider"), provider.trimmed());
    params.insert(QStringLiteral("api_format"), cleanFmt);
    if (!model.trimmed().isEmpty()) {
        params.insert(QStringLiteral("model"), model.trimmed());
    }
    if (!baseUrl.trimmed().isEmpty()) {
        params.insert(QStringLiteral("base_url"), baseUrl.trimmed());
    }
    if (!apiKey.trimmed().isEmpty()) {
        params.insert(QStringLiteral("api_key"), apiKey.trimmed());
    }
    if (!extraHeaders.trimmed().isEmpty()) {
        params.insert(QStringLiteral("extra_headers"), extraHeaders.trimmed());
    }

    m_engine->sendRequest(
        QStringLiteral("test_llm"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            if (!m_settings) {
                return;
            }
            if (!ok) {
                m_settings->setConnectionTestResult(false, err);
                return;
            }
            const bool connOk = res.value(QStringLiteral("ok")).toBool(false);
            const int latency = res.value(QStringLiteral("latency_ms")).toInt(0);
            if (connOk) {
                m_settings->setConnectionTestResult(true, tr("Connected (%1 ms)").arg(latency));
            } else {
                m_settings->setConnectionTestResult(
                    false, res.value(QStringLiteral("error")).toString(tr("Connection failed")));
            }
        },
        15000);
}

void WorkbenchController::fetchProviderModels(const QString &provider,
                                                const QString &baseUrl,
                                                const QString &apiKey,
                                                const QString &apiFormat,
                                                const QString &extraHeaders) {
    if (!m_settings) {
        return;
    }
    m_settings->setFetchingModels(true);
    if (!m_engine->isRunning()) {
        m_settings->setFetchedModelsResult({}, tr("Engine is offline."));
        return;
    }

    const QString cleanFmt = normalizeApiFormat(apiFormat);

    QJsonObject params;
    params.insert(QStringLiteral("provider"), provider.trimmed());
    params.insert(QStringLiteral("api_format"), cleanFmt);
    if (!baseUrl.trimmed().isEmpty()) {
        params.insert(QStringLiteral("base_url"), baseUrl.trimmed());
    }
    if (!apiKey.trimmed().isEmpty()) {
        params.insert(QStringLiteral("api_key"), apiKey.trimmed());
    }
    if (!extraHeaders.trimmed().isEmpty()) {
        params.insert(QStringLiteral("extra_headers"), extraHeaders.trimmed());
    }

    m_engine->sendRequest(
        QStringLiteral("list_models"),
        params,
        [this](bool ok, const QJsonObject &res, const QString &err) {
            if (!m_settings) {
                return;
            }
            if (!ok) {
                m_settings->setFetchedModelsResult({}, err);
                return;
            }
            const bool listOk = res.value(QStringLiteral("ok")).toBool(false);
            if (!listOk) {
                m_settings->setFetchedModelsResult(
                    {}, res.value(QStringLiteral("error")).toString(tr("Failed to fetch models")));
                return;
            }
            QStringList models;
            const QJsonArray arr = res.value(QStringLiteral("models")).toArray();
            models.reserve(arr.size());
            for (const QJsonValue &val : arr) {
                const QString m = val.toString().trimmed();
                if (!m.isEmpty()) {
                    models.append(m);
                }
            }
            if (models.isEmpty()) {
                m_settings->setFetchedModelsResult({}, tr("No models returned by endpoint"));
            } else {
                m_settings->setFetchedModelsResult(models, QString());
            }
        },
        15000);
}

void WorkbenchController::seedDemoState(const QString &state) {
    m_demoSeeded = true;
    DemoSeeder::seed(this, m_updater, m_diagnostics, state);
}
