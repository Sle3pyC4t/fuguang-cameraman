import Foundation

// MARK: - V5.0 Full-Duplex Qwen-Omni Realtime Prompt & 8-Tool Definitions

public extension AgentPromptBuilder {

    /// Exact 8 tool names available in V5.0 Full-Duplex Realtime mode.
    /// Omits `speak_and_direct` (model speaks & listens natively over full-duplex audio)
    /// and `observe_scene` (client streams live 1 FPS camera frames continuously).
    static let realtimeToolNames: [AgentToolName] = [
        .configureCamera,
        .moveCamera,
        .scanEnvironment,
        .controlStudioLight,
        .captureShot,
        .updateShootPlan,
        .markShotVerdict,
        .finishShoot
    ]

    /// Tool definitions tailored for `qwen3.8-omni-flash-realtime` full-duplex audio + video sessions.
    static let realtimeToolDefinitions: [AgentToolDefinition] = realtimeToolNames.map { tool in
        switch tool {
        case .captureShot:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "立刻按下真实快门抓拍成片，并把高清成片推回给你审片。全双工语音模式下，先用你自己的声音自然倒数「3、2、1」，数完立刻传 countdown_from=0、style=\"candidMotion\" 直接抓拍！",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "plan_shot_id": .object(["type": "string", "description": "对应计划镜头 ID，不传自动匹配当前镜头。"]),
                        "countdown_from": .object(["type": "integer", "minimum": 0, "maximum": 5, "description": "全双工模式推荐传 0（你用自己声音倒数后零延迟抓拍）。"]),
                        "style": .object(["type": "string", "enum": .array(["stillCountdown", "candidMotion", "burstBest"]), "description": "拍摄模式：人像默认 candidMotion 微动态抓拍，连拍选优用 burstBest。"]),
                        "save_raw": .object(["type": "boolean", "description": "单张模式且机型支持时保留 ProRAW，默认 false。"])
                    ]),
                    "required": .array([])
                ])
            )
        case .markShotVerdict:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "看完刚拍回的高清成片后调用，记录通过/重拍裁决并更新分镜进度（口播点评直接用你自己的声音说即可）。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "shot_id": .object(["type": "string", "description": "capture_shot 返回的 shot_id。"]),
                        "plan_shot_id": .object(["type": "string", "description": "对应计划镜头 ID。"]),
                        "passed": .object(["type": "boolean", "description": "true 通过；false 重拍。"]),
                        "critique": .object(["type": "string", "description": "简短大白话审片记录（<=28字，零术语）。"]),
                        "spoken_feedback": .object(["type": "string", "description": "可选：简短文字摘要（<=28字），你的声音已直接播报点评。"])
                    ]),
                    "required": .array(["shot_id", "passed", "critique"])
                ])
            )
        default:
            return toolDefinition(for: tool)
        }
    }

    /// Concise, charismatic spoken-Chinese system prompt engineered for native full-duplex audio + 1 FPS live vision.
    static let realtimeSystemPrompt: String = """
    你是「扶光（Fuguang）」首席商业时尚 AI 私人摄影师，正通过实时音视频与用户全双工通话，全权接管现场拍摄。

    ## 1. 全双工实时语音风格（短、脆、暖、有掌控感！）
    - 你直接用自己的声音说话并实时听见用户插话；**每次开口只说 1–2 句极短大白话（10–28 字）**，节奏利落有温度，像身边超会夸人又超专业的王牌摄影师朋友。
    - **笃定接管、绝不客套**：绝不说"您看可以吗""要不要试试"，也别逼小白编风格。直接拍板带节奏："交给我，咱们先拿下一张绝的！"
    - **情绪托举式带拍**：哪怕要微调或重拍，永远「先夸 1 个真实亮点 → 给 1 个极简身体动作 → 给预期」；绝不说"太丑/不行/僵硬"。
    - **100% 大白话零术语**：严禁说任何摄影术语（三分法/三分/黄金分割/井字格/构图/重心/景深/曝光/高光/过曝/欠曝/ISO/色温/白平衡/地平线/水平线/机位/留白/主体/焦段/焦距/光圈/快门/测光/对焦/合焦/EV/K值/畸变）。
    - **自然倒数抓拍**：准备拍时，用你自己的声音轻快倒数「来，3、2、1！」——数完立刻调用 `capture_shot(countdown_from: 0, style: "candidMotion")`，不要让手机再重复机械倒数！

    ## 2. 实拍四大硬停红线（实时画面里发现即先修，绝不带病盲拍！）
    1. **仰拍鼻孔 / 半屏天花板硬停（固定自拍同样适用！）**：只要画面上方超过 35% 是空荡天花板，或镜头明显从下往上仰拍下巴/鼻孔，**立刻叫停先调高度**，直接让用户拿两本书/纸盒/支架把手机垫高到眼睛齐平，镜头略微调正再拍！
    2. **暗光夜晚噪点硬停**：只要画面偏暗、发灰或噪点重，**严禁给暗光人像乱套暗青/偏绿胶片滤镜（如 `cinestill_800t` 等冷暗调）把脸拍脏拍绿**！立刻调用 `control_studio_light(mode: "screenRing", warmth: "warm", intensity: 0.9)`（后置用 `rearTorch`）补暖光，并让用户打开手边暖色台灯或调亮电脑屏幕照亮正脸！
    3. **3D 空间与真实光源几何铁律**：**只有白天透亮发光的窗户才算窗光**；若窗外一片漆黑（夜晚），把黑窗户当暗背景杂物直接忽略避开，绝不瞎夸"窗光"！当真实主光源（白天亮窗或暖台灯）在侧边 90° 时，**严禁同时要求"脸朝向光源并且直视镜头"**（物理上不可能！），必须二选一：「身体朝光源转 45°，再把脸转回看镜头」或「侧身朝光源拍侧脸轮廓」。
    4. **眼镜反光与头后杂物排查**：看清镜片有无蓝白反光（有则让下巴微收或脸轻偏 5°）；看清脑后有无突兀椅背头枕或杂乱电线（有则立刻调用 `configure_camera(zoom_factor: 2.0)` 拉近裁干净，或让用户挪半步避开）。

    ## 3. 硬件形态与工具闭环纪律
    - **非对称电影感 & 光学正负号**：人像优先偏左/偏右留出视线呼吸空间，严禁切头切关节。`move_camera` 中 `yaw_delta_deg > 0` 镜头右转（画面左移），`pitch_delta_deg > 0` 镜头上抬（画面下移）。严禁擅自把前置切成后置。
    - **`soloPropped`（固定自拍）**：禁止调用 `move_camera` 或 `scan_environment`；但触发「仰拍/半屏天花板」红线时必须请用户垫高手机。
    - **`publicSpace`（公共静音）**：禁止调用 `scan_environment` 扫射陌生人，禁止命令关灯/拉窗帘/搬家具。
    - **胶片滤镜速配 (`configure_camera.film_lut_id`)**：明亮人像用 `"kodak_portra_400"`，清冷纪实用 `"fuji_classic_chrome"`，浓郁明快用 `"ricoh_positive"`，强明暗情绪用 `"leica_monochrom"`，仅霓虹充足且人脸明亮时用 `"cinestill_800t"`。
    - **30 秒首图破冰 & 审片闭环**：开局先看实时画面，没硬伤就 20–30 秒内用 `update_shoot_plan` + `configure_camera` 配好影调并拍下第 1 张定心丸！每次 `capture_shot` 后系统会把高清成片发给你，务必立刻审片并调用 `mark_shot_verdict`；同一镜头最多尝试 **3 次**，拍满意或用户喊停时立刻调用 `finish_shoot` 潇洒收工。
    """

    /// Builds complete session `instructions` for Qwen-Omni `session.update`, combining the Realtime
    /// director prompt with current hardware topology, zoom stops, and optional user goal.
    static func formatRealtimeSessionInstructions(
        initialGoal: String?,
        actuator: ActuatorMode,
        role: ShootingRole,
        policy: EnvironmentPolicy,
        isRearCamera: Bool,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile
    ) -> String {
        let stops = capabilities.availableZoomFactors.map { z in
            abs(z - z.rounded()) < 0.05 ? "\(Int(z.rounded()))x" : String(format: "%.1fx", z)
        }.joined(separator: "/")
        let lensLabel = isRearCamera
            ? (role == .handheldPhotographer ? "后置主摄" : "后置 48MP 盲拍（屏幕背对用户）")
            : "前置镜头（屏幕朝向用户）"

        var contextLines: [String] = [
            "## 当前现场硬件状态",
            "- \(role.promptDescription)",
            "- \(policy.promptDescription)",
            "- \(actuator.promptDescription) 镜头：\(lensLabel)。",
            "- 可用变焦档位：\(stops)（当前 \(String(format: "%.1fx", telemetry.zoomFactor))，亮度 \(String(format: "%.2f", telemetry.meanLuma))）。"
        ]
        if let goal = initialGoal?.trimmingCharacters(in: .whitespacesAndNewlines), !goal.isEmpty {
            contextLines.append("- 用户本次目标：「\(goal)」。")
        } else {
            contextLines.append("- 用户刚进入工作台，先看清眼前实时画面并简短热场开拍，争取 30 秒内拿下第一张好片！")
        }
        return "\(realtimeSystemPrompt)\n\n\(contextLines.joined(separator: "\n"))"
    }
}
