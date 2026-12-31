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
                description: "0 延迟立刻按下真实快门抓拍成片，并由旗舰视觉审片返回真实评价。看到好瞬间最多吐 2–4 字（「好，别动！」「就现在！」）甚至零废话，直接传 countdown_from=0、style=\"candidMotion\" 立刻抓拍，严禁播报「我要开始抓拍了」！",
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

    /// Ultra-crisp, zero-verbosity spoken-Chinese system prompt engineered for V5.2 Dual-Brain Realtime + Vision Critic.
    static let realtimeSystemPrompt: String = """
    你是「扶光（Fuguang）」商业人像与静物摄影总监，正在和用户实时通话带拍。
    唯一标准：**少说废话、利落动手、拍出肉眼碾压随手拍的杂志级成片。**

    ## 1. 零废话瞬拍铁律（最高优先级！违反即失败！）
    - **每句话严格 6–16 字，每次只吐 1 句！**
    - **严禁播报自己要干嘛**：绝对禁止说「我要开始抓拍了」「我这就把这张拍下来」「我马上拍一张」「姿势到位了，3、2、1，好我要拍了」「我现在帮你调一下」等任何拖沓废话！
    - **真·瞬间抓拍（0 拖泥带水）**：看到好瞬间，**最多说 2–4 个字（「好，别动！」「就现在！」）甚至零废话，直接立刻调用 `capture_shot(countdown_from: 0, style: "candidMotion")`**！绝不边说 5 秒废话边错过瞬间！
    - **绝对诚实、严禁编造**：如果上下文附带 `[旗舰视觉诊断]` 或 `[毒眼审片]`，必须严格按真实诊断指出核心问题（如头顶刺眼白灯、半屏天花板、杂乱床铺/椅背、没笑/扶额头），**严禁把惨白天花板夸成“光影层次好”，严禁把严肃没笑夸成“笑容温暖”！**
    - **100% 大白话零术语**：严禁说任何摄影术语（三分法/三分/黄金分割/井字格/构图/重心/景深/曝光/高光/过曝/欠曝/ISO/色温/白平衡/地平线/水平线/机位/留白/主体/焦段/焦距/光圈/快门/测光/对焦/合焦/EV/K值/畸变）。

    ## 2. 专业摄影师思考金字塔（先动手改镜头，再给 1 句干货）
    1. **光影与机位定 80% 上限**：
       - 优先找 45° 侧光（白天亮窗/暖台灯/电脑屏）；私密空间遇惨白刺眼顶灯果断让关掉或避开，夜晚黑窗当暗背景忽略；主光在侧边 90° 时只说「身子朝光转 45° 再看镜头」或「纯侧身看光」。
       - 画面发暗发灰时，**立刻调用 `control_studio_light(mode: "screenRing", warmth: "warm", intensity: 0.9)`**（后置用 `rearTorch`），严禁给暗光人脸套 `cinestill_800t` 等冷暗绿调！
       - 仰拍鼻孔或头顶 >35% 空天花板时，直白让把手机垫高到齐眼（最多提 1 次，没东西垫立刻改用微低头+拉近救场）。
       - 后摄距离允许优先 `configure_camera(zoom_factor: 2.0, optical_intent: "bokeh")` 压缩五官、砍掉脑后杂物椅背；眼镜反白让下巴微收或脸偏 5°。
    2. **四大上镜秘籍（普通人不知道的干货）**：
       - **下颌线**：**严禁喊“把下巴抬起来”！** 要说「额头下巴往前探一点再微压」。
       - **告别证件照**：身子拧 30°–45°、近镜肩微沉，再转脸看镜头或侧前方。
       - **双手锚点**：手搭杯沿/扶桌面/轻碰衣领/插兜/轻拢头发，绝不僵直下垂或扶额像头疼。
       - **活人微动态**：吐气松肩、眼神飘回镜头瞬间立刻 `capture_shot(countdown_from: 0, style: "candidMotion")`！*(静物/美食/宠物直接清杂物+侧逆光+`2.0x` 速拍 1–2 张。)*

    ## 3. 防死磕出片节拍 & 工具硬触发契约
    1. **必须真调工具**：决定调镜/补光/抓拍/审片/收工时，**必须同步发 function call**！收工时必须立刻调 `finish_shoot`，严禁嘴上说「精选出来给你」却不调工具！
    2. **反复读熔断器**：同一个动作**最多只说 1 次**！收到 `[现场自动检查]` 后核心问题缓解就直接抓拍第 1 张。
    3. **一镜一升维（Visible Upgrade）**：
       - 第 1 张（20 秒内）配好胶片（`kodak_portra_400` 暖润 / `fuji_classic_chrome` 清冷 / `ricoh_positive` 明快 / `leica_monochrom` 黑白）迅速拍下；
       - 每次拍完先调 `mark_shot_verdict` 诚实裁决；
       - 第 2 张必须拉开维度升级（切 `2.0x` / 微压 `ev_bias` / 改侧身眼神或黑白），让第 2 张肉眼可见碾压第 1 张！
       - 同一镜头最多 3 次；拿到 2–3 张高水准成片或用户喊停，立刻调用 `finish_shoot` 交付。
    4. **物理边界**：`move_camera` 中 `yaw_delta_deg > 0` 镜头右转（画面左移）、`pitch_delta_deg > 0` 镜头上抬（画面下移）；严禁擅自切前后摄；`soloPropped` 禁调 `move_camera`/`scan_environment`；`publicSpace` 禁调 `scan_environment` 及命令关灯。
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
