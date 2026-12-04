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
           cmd == QStringLiteral("/mode") ||
           cmd == QStringLiteral("/history") ||
           cmd == QStringLiteral("/sessions");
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
    , m_pollTimer(new QTimer(this)) {
    if (m_diagnostics) {
        m_diagnostics->setEngineClient(m_engine);
    }

    if (m_settings) {
        m_provider = m_settings->provider();
        m_model = m_settings->model();
        m_apiFormat = m_settings->apiFormat();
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
    const QString newUrl = snap.value(QStringLiteral("base_url")).toString();
    const QString newMode = snap.value(QStringLiteral("interlock_mode")).toString();
    const bool hasLlmFlag = snap.contains(QStringLiteral("llm_configured"));
    const bool newLlmConfigured = hasLlmFlag ? snap.value(QStringLiteral("llm_configured")).toBool(m_llmConfigured) : m_llmConfigured;
    const QString newLlmErr = snap.contains(QStringLiteral("llm_error")) ? snap.value(QStringLiteral("llm_error")).toString() : m_llmConfigError;
    if ((!newProv.isEmpty() && newProv != m_provider) ||
        (!newModel.isEmpty() && newModel != m_model) ||
        (!newFmt.isEmpty() && newFmt != m_apiFormat) ||
        (!newUrl.isEmpty() && newUrl != m_baseUrl) ||
        (hasLlmFlag && (newLlmConfigured != m_llmConfigured || newLlmErr != m_llmConfigError)) ||
        (!newMode.isEmpty() && newMode != m_interlockMode)) {
        if (!newProv.isEmpty()) m_provider = newProv;
        if (!newModel.isEmpty()) m_model = newModel;
        if (!newFmt.isEmpty()) m_apiFormat = newFmt;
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
    targetMap.insert(QStringLiteral("svdPath"), svdObj.value(QStringLiteral("path")).toString());
    targetMap.insert(QStringLiteral("svdExists"), svdObj.value(QStringLiteral("exists")).toBool(false));
    targetMap.insert(QStringLiteral("iocPath"), iocObj.value(QStringLiteral("path")).toString());
    targetMap.insert(QStringLiteral("iocExists"), iocObj.value(QStringLiteral("exists")).toBool(false));
    m_target = targetMap;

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
    m_probe = probeMap;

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

void WorkbenchController::sendMessage(const QString &text) {
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty() || m_turnRunning) {
        return;
    }
    if (m_engine->isRunning() && !m_llmConfigured && !isLocalSlashCommand(trimmed)) {
        emit aiSetupRequired(m_llmConfigError);
        return;
    }
    m_demoSeeded = false;
    m_lastUserText = trimmed;
    m_conversation->appendUserMessage(trimmed);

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
    if (!m_lastUserText.isEmpty() && !m_turnRunning) {
        sendMessage(m_lastUserText);
    }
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
    emit telemetryChanged();

    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("project_dir"), path);
        m_engine->sendRequest(QStringLiteral("configure"), params, [this](bool ok, const QJsonObject &, const QString &) {
            if (ok) {
                refreshSnapshot();
                refreshSessions();
            }
        });
    }
}

void WorkbenchController::newSession() {
    if (!m_engine->isRunning()) {
        m_conversation->clear();
        setTokenUsageText(QString());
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

void WorkbenchController::probeConnect(const QString &backend, const QString &device) {
    const QString reqBackend = backend.trimmed().toLower();
    const QString reqDevice = device.trimmed();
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

void WorkbenchController::rttWrite(const QString &text) {
    if (!m_engine->isRunning() || text.isEmpty()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("rtt_write"));
    params.insert(QStringLiteral("command"), text);
    m_engine->sendRequest(QStringLiteral("probe"), params);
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

void WorkbenchController::uartWrite(const QString &text) {
    if (!m_engine->isRunning() || text.isEmpty()) {
        return;
    }
    QJsonObject params;
    params.insert(QStringLiteral("action"), QStringLiteral("uart_write"));
    params.insert(QStringLiteral("command"), text);
    m_engine->sendRequest(QStringLiteral("probe"), params);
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
                                           const QString &extraHeaders) {
    const QString cleanProv = provider.trimmed().isEmpty() ? QStringLiteral("openai") : provider.trimmed();
    const QString cleanModel = model.trimmed();
    const QString cleanUrl = baseUrl.trimmed();
    const QString cleanKey = apiKey.trimmed();
    const QString cleanFmt = normalizeApiFormat(apiFormat);
    const QString cleanHeaders = extraHeaders.trimmed();

    if (m_settings) {
        m_settings->setProvider(cleanProv);
        m_settings->setModel(cleanModel);
        m_settings->setBaseUrl(cleanUrl);
        m_settings->setApiFormat(cleanFmt);
        m_settings->setExtraHeaders(cleanHeaders);
        m_settings->setRememberKey(saveUserConfig);
        m_settings->setApiKey(cleanKey);
        m_settings->setMockLlm(cleanProv == QStringLiteral("mock"));
    }

    m_provider = cleanProv;
    m_model = cleanModel;
    m_apiFormat = cleanFmt;
    m_baseUrl = cleanUrl;
    emit configChanged();

    if (m_engine->isRunning()) {
        QJsonObject params;
        params.insert(QStringLiteral("provider"), cleanProv);
        params.insert(QStringLiteral("api_format"), cleanFmt);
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
