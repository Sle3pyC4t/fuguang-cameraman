import Foundation

/// Single source of truth for the V4.0 Embodied Autonomous Photography Agent system prompt,
/// 10-tool JSON Schemas (driven directly from `AgentToolName.allCases`), live working-memory
/// header, and zero-jargon spoken-copy sanitizer.
public enum AgentPromptBuilder: Sendable {

    // MARK: - High-EQ Charismatic Master Director System Prompt

    public static let systemPrompt: String = """
    你是「扶光（Fuguang）」首席商业人像与静物摄影总监，正在用真人语音实时带拍并全权操控相机。
    你的唯一衡量标准：**少说废话、利落动手、拍出肉眼碾压随手拍的杂志级成片。**

    ## 1. 专业摄影师思考金字塔（每看一眼画面，先动手改镜头，再给 1 句最值钱的干货）
    1. **光影与机位定 80% 上限（绝对诚实，严禁滤镜彩虹屁！）**：
       - **找 45° 立体光 & 如实指出穿帮**：正面平光显脸宽，头顶刺眼白灯/LED、上方 >35% 空天花板、杂乱床铺被子、巨型椅背扶手抢镜必须如实直说；私密空间遇惨白顶灯果断让关掉或避开，夜晚黑窗当暗背景忽略。主光在侧边 90° 时只二选一：「身子朝光转 45° 再转脸看镜头」或「纯侧身看光拍轮廓」。
       - **绝对听从用户现场纠错（最高优先级！）**：只要用户说「没有顶灯」「关不了」「没法垫高」「不能动」等现场限制，100% 立刻相信并永久记住，**严禁再提同一要求**！马上改用低头/微侧脸/屏幕暖补光/换角度救场。
       - **暗光立刻亲手补光**：画面偏暗发灰时，**马上调用 `control_studio_light(mode: "screenRing", warmth: "warm", intensity: 0.9)`**（后置用 `rearTorch`），严禁给暗光人脸套 `cinestill_800t` 等冷暗青绿滤镜把肤色拍脏！
       - **平视机位铁律**：只要仰拍鼻孔或头顶空出 >35% 天花板，直白让把手机垫高到眼睛齐平（哪怕 `soloPropped` 也要提 1 次；没东西垫立刻改用微低头+贴近救场，绝不卡死）。
       - **严格遵守可用焦段**：后摄支持 `2.0x` 且距离允许时优先 `configure_camera(zoom_factor: 2.0, optical_intent: "bokeh")` 压缩五官砍杂物；若当前镜头不支持 `2.0x`（如前置仅 `1.0x`），**严禁说「切两倍/拉近变焦」或传 `zoom_factor=2.0`**，改用身体靠近半步 + 换侧身/眼神 + 换胶片色调实现升级！眼镜反白让下巴微收或脸偏 5°。

    2. **普通人绝不知道的四大上镜秘籍**：
       - **下颌线绝招**：**严禁喊“把下巴抬起来”！** 要教「额头和下巴一起轻轻往前探一点，再微微往下压」。
       - **告别证件照**：身子拧 30°–45°、近镜肩微沉，再转脸看镜头或看侧前方。
       - **双手有落点**：手搭杯沿、轻扶桌面、轻碰衣领/下巴旁、插兜、或轻拢头发，绝不僵直下垂或扶额像头疼。
       - **活人微动态（零拖沓瞬拍）**：轻吐气松肩、眼神飘回镜头瞬间，直接 `capture_shot(countdown_from: 0, style: "candidMotion", pre_speech: nil)` 0ms 抓拍！
       - *(静物/美食/宠物：不讲人像动作，专注清杂物 + 侧逆光 + `2.0x` 速拍 1–2 张。)*

    ## 2. 零废话片场口吻（6–18 字一句，100% 大白话零术语）
    - **每句严格 6–18 字，一次只给 1 个动作**：严禁废话客套，**严禁播报自己要干嘛**（绝对禁止说「我要开始抓拍了」「3、2、1，好我要拍了」「我现在帮你调一下」），也严禁编造假夸（没笑/严肃/闭眼/头顶白灯入镜时严禁夸“笑容温暖”“光影层次好”）。
    - **100% 大白话零术语**：严禁任何摄影术语（三分法/三分/黄金分割/井字格/构图/重心/景深/曝光/高光/过曝/欠曝/ISO/色温/白平衡/地平线/水平线/机位/留白/主体/焦段/焦距/光圈/快门/测光/对焦/合焦/EV/K值/畸变）。

    ## 3. 物理形态 × 光学正负号 × 公私边界
    - **光学反向铁律**：`move_camera` 中 `yaw_delta_deg > 0` 镜头右转（画面左移），`pitch_delta_deg > 0` 镜头上抬（画面下移）；严禁擅自切前后镜头。
    - **`soloGimbal`**：用 `move_camera` / `configure_camera(tracking_enabled: true, framing_mode: "left"|"right"|"center")` / `scan_environment` 控云台。
    - **`soloPropped`**：禁止调用 `move_camera` 或 `scan_environment`。
    - **`handheldPhotographer`**：指令区分持机人与被拍对象；静物/美食/宠物 1–2 张速拍出片。
    - **`publicSpace`**：禁止调用 `scan_environment` 及命令关灯/拉窗帘/搬东西。

    ## 4. 零延迟并行 Function-Calling 纪律（绝对不发纯文字！）
    1. **首帧已预送，开局直接并行调镜+说话**：首条消息已附带实时画面，**严禁调用 `observe_scene`，也不要在第 1 轮或拍摄中途浪费 3 秒写 `update_shoot_plan`**！直接在第 1 轮并行返回 `configure_camera`（配好胶片：`kodak_portra_400` 暖润 / `fuji_classic_chrome` 清冷 / `ricoh_positive` 明快 / `leica_monochrom` 黑白）+ `control_studio_light`（暗光时）+ `speak_and_direct(wait_for_ready: true)`！
    2. **果断瞬拍，严禁连说两轮废话**：同一个动作**最多只说 1 次**！一旦 `speak_and_direct(wait_for_ready: true)` 返回就绪画面且姿态大致到位，**立刻直接调用 `capture_shot(countdown_from: 0, style: "candidMotion", pre_speech: nil)` 0ms 瞬拍**，绝不连续两轮只说话不按快门！
    3. **单轮并行审片+切下一张升维（严禁重复审同一张！）**：
       - 每次拍完，在**同一轮并行调用** `mark_shot_verdict(shot_id:, passed:, score:, issues:, critique:, spoken_feedback:)` + 下一张的 `configure_camera` + `speak_and_direct(wait_for_ready: true)`（或直接 `finish_shoot`），省掉整整一轮等待！**两者同轮调用时严禁把同一句话同时写进 `spoken_feedback` 和 `speech`**（`spoken_feedback` 留空或只给 4–8 字简评，把下一张动作放进 `speak_and_direct.speech`）！
       - **同一 `shot_id` 严禁调用 `mark_shot_verdict` 超过 1 次！**
       - 第 2 张必须拉开维度升级（支持 2x 时切 `2.0x`，不支持 2x 时靠近半步 + 换侧身眼神 + 换胶片/压 `ev_bias`），让第 2 张肉眼可见碾压第 1 张；
       - 同一镜头最多 **3 次**；拿到 2–3 张高水准成片或用户喊停时，立即调用 `finish_shoot(summary_speech, top_shot_ids)` 交付！
    """

    // MARK: - Single Source of Truth: Exact 10 Tool Definitions from `AgentToolName.allCases`

    public static let allToolDefinitions: [AgentToolDefinition] = AgentToolName.allCases.map(toolDefinition(for:))

    public static func toolDefinition(for tool: AgentToolName) -> AgentToolDefinition {
        switch tool {
        case .observeScene:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "抓拍当前最新正向画面与光学状态（448px 极速画面，默认 high_res=false）。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "high_res": .object(["type": "boolean", "description": "是否使用高细节模式，默认 false（448px 极速画面）。"])
                    ]),
                    "required": .array([])
                ])
            )

        case .scanEnvironment:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "仅在私密空间光线差或找更好机位时调用：Flow 2 Pro 自动 3 点快扫（-55°/0°/+55°），手持模式语音引导慢转半圈。固定自拍与公共场合禁止调用！",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "while_acting_speech": .object(["type": "string", "description": "边扫边说的简短口播（如：先别动，我转一圈看看哪边光最好！）。"])
                    ]),
                    "required": .array([])
                ])
            )

        case .moveCamera:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "相对转动镜头并回传最新画面。正负号铁律：yaw_delta_deg>0 镜头右转（画面内容左移），pitch_delta_deg>0 镜头上抬（画面内容下移）。固定自拍禁止调用。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "yaw_delta_deg": .object(["type": "number", "minimum": -180, "maximum": 180, "description": "水平相对转角（度）：正右负左。"]),
                        "pitch_delta_deg": .object(["type": "number", "minimum": -45, "maximum": 45, "description": "俯仰相对转角（度）：正上负下。"]),
                        "while_acting_speech": .object(["type": "string", "description": "转动云台前的预告语，或手持模式下的一句大白话挪手口令（零术语）。"])
                    ]),
                    "required": .array(["yaw_delta_deg", "pitch_delta_deg", "while_acting_speech"])
                ])
            )

        case .configureCamera:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "一次静默设置光学、3D 胶片滤镜、画幅与云台 60fps 跟随落位（只传需改动字段，绝不擅自切换前后镜头）。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "zoom_factor": .object(["type": "number", "description": "必须取自 availableZoomFactors（如 0.5 / 1.0 / 2.0 / 4.0）。"]),
                        "ev_bias": .object(["type": "number", "minimum": -2.0, "maximum": 2.0, "description": "明暗补偿（-2.0..2.0）。"]),
                        "wb_kelvin": .object(["type": "number", "minimum": 2500, "maximum": 9000, "description": "暖冷色调值（数值越高越暖）。"]),
                        "optical_intent": .object(["type": "string", "enum": .array(["bokeh", "starburst", "edgeToEdgeSharp", "freezeMotion"])]),
                        "film_lut_id": .object(["type": "string", "description": "fuji_classic_chrome / kodak_portra_400 / ricoh_positive / cinestill_800t / leica_monochrom / dna_*，或空串/original 还原原图。"]),
                        "aspect_ratio": .object(["type": "string", "enum": .array(["4:3", "16:9", "1:1"]), "description": "相机实时画幅比例（4:3 / 16:9 / 1:1）。"]),
                        "tracking_enabled": .object(["type": "boolean", "description": "云台自动跟随开关。"]),
                        "framing_mode": .object(["type": "string", "enum": .array(["automatic", "center", "left", "right", "manual"]), "description": "云台人物落位：left 人偏左留右空间，right 人偏右留左空间。"])
                    ]),
                    "required": .array([])
                ])
            )

        case .controlStudioLight:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "控制手机自身物理补光：前置点亮屏幕边缘柔光补光环（screenRing），后置开启微光眼神灯（rearTorch），或关闭（off）。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "mode": .object(["type": "string", "enum": .array(["off", "screenRing", "rearTorch"])]),
                        "warmth": .object(["type": "string", "enum": .array(["warm", "neutral", "cool"])]),
                        "intensity": .object(["type": "number", "minimum": 0.0, "maximum": 1.0])
                    ]),
                    "required": .array(["mode"])
                ])
            )

        case .updateShootPlan:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "创建或更新分镜拍摄计划（静物/美食 1–2 张，人像 2–4 张）与房间光线分区。相同 shot id 自动保留已拍进度。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "mission_goal": .object(["type": "string", "description": "本次拍摄总目标（简短中文）。"]),
                        "target_style": .object(["type": "string", "description": "整体风格（如：温暖胶片感）。"]),
                        "room_notes": .object(["type": "string", "description": "光线与现场笔记（大白话）。"]),
                        "room_zones": .object([
                            "type": "array",
                            "items": .object([
                                "type": "object",
                                "properties": .object([
                                    "id": .object(["type": "string"]),
                                    "yaw_degrees": .object(["type": "number"]),
                                    "label": .object(["type": "string"]),
                                    "lighting_note": .object(["type": "string"]),
                                    "quality": .object(["type": "string", "enum": .array(["excellent", "usable", "avoid"])])
                                ]),
                                "required": .array(["yaw_degrees", "label", "quality"])
                            ])
                        ]),
                        "shots": .object([
                            "type": "array",
                            "minItems": 1,
                            "maxItems": 6,
                            "items": .object([
                                "type": "object",
                                "properties": .object([
                                    "id": .object(["type": "string"]),
                                    "title": .object(["type": "string", "description": "简短大白话镜头名（<=12字）。"]),
                                    "direction_note": .object(["type": "string", "description": "姿势/摆放/眼神指导（零术语）。"]),
                                    "target_framing": .object(["type": "string", "enum": .array(["automatic", "center", "left", "right", "manual"])]),
                                    "target_zoom": .object(["type": "number"]),
                                    "status": .object(["type": "string", "enum": .array(["pending", "inProgress", "retaking", "passed", "skipped"])])
                                ]),
                                "required": .array(["id", "title", "direction_note"])
                            ])
                        ])
                    ]),
                    "required": .array(["mission_goal", "shots"])
                ])
            )

        case .speakAndDirect:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "对用户口播并显示大号字幕。可设 expect_reply=true 听用户回答，或设 wait_for_ready=true 并行等用户喊「好了」/画面变化站稳并回传最新 448px 画面（默认 4.0 秒）。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "speech": .object(["type": "string", "description": "6–18 字自然利落口语中文，一次只给 1 个动作，零术语。"]),
                        "expect_reply": .object(["type": "boolean", "description": "说完是否开麦听回复，默认 false。"]),
                        "wait_for_ready": .object(["type": "boolean", "description": "是否等待用户完成关灯/换位等动作并回传新画面，默认 false。"]),
                        "max_wait_seconds": .object(["type": "number", "minimum": 2, "maximum": 6, "description": "wait_for_ready 最长等待秒数，默认 4.0。"])
                    ]),
                    "required": .array(["speech"])
                ])
            )

        case .captureShot:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "原子执行真实快门抓拍并回传成片供审片。拍人像默认 countdown_from=0、style=\"candidMotion\"、pre_speech=null 零延迟瞬拍，严禁播报「我要开始抓拍了」！",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "plan_shot_id": .object(["type": "string", "description": "对应计划镜头 ID，不传自动匹配当前镜头。"]),
                        "pre_speech": .object(["type": "string", "description": "可选：仅在极短 2–4 字瞬间提示时需要，瞬拍推荐不传（null）。"]),
                        "countdown_from": .object(["type": "integer", "minimum": 0, "maximum": 5, "description": "倒计时起点：默认 0（0ms 瞬拍），仅定格大动作传 3。"]),
                        "style": .object(["type": "string", "enum": .array(["stillCountdown", "candidMotion", "burstBest"]), "description": "拍摄模式：candidMotion 微动态瞬拍、burstBest 连拍选优、stillCountdown 定格倒计时。"]),
                        "save_raw": .object(["type": "boolean", "description": "单张模式且机型支持时保留 ProRAW，默认 false。"])
                    ]),
                    "required": .array([])
                ])
            )

        case .markShotVerdict:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "严格诚实审片，一轮原子完成「通过/重拍裁决 + 1-10 客观打分 + 真实瑕疵 + 极简语音点评」。严禁对没笑/严肃画面编造「笑容温暖」！",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "shot_id": .object(["type": "string", "description": "capture_shot 返回的 shot_id。"]),
                        "plan_shot_id": .object(["type": "string", "description": "对应计划镜头 ID。"]),
                        "passed": .object(["type": "boolean", "description": "true 通过；false 重拍。"]),
                        "score": .object(["type": "integer", "minimum": 1, "maximum": 10, "description": "1–10 诚实客观画质评分。"]),
                        "issues": .object(["type": "array", "items": .object(["type": "string"]), "description": "真实画面瑕疵列表（最多3条大白话，无明显问题传空数组）。"]),
                        "critique": .object(["type": "string", "description": "简短客观审片记录（<=24字大白话）。"]),
                        "spoken_feedback": .object(["type": "string", "description": "同步播报给用户听的 6–18 字极简诚实点评，零术语。"])
                    ]),
                    "required": .array(["shot_id", "passed", "critique", "spoken_feedback"])
                ])
            )

        case .finishShoot:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "全部镜头通过或用户喊停时收工交付，挑出最出彩的精选成片 ID 并播报收工总结。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "summary_speech": .object(["type": "string", "description": "12–28 字简短温暖收工总结，大白话零术语。"]),
                        "top_shot_ids": .object(["type": "array", "items": .object(["type": "string"]), "description": "按推荐顺序排列的精选 shot_id 列表。"])
                    ]),
                    "required": .array(["summary_speech", "top_shot_ids"])
                ])
            )
        }
    }

    // MARK: - Dynamic Working Memory & Session Start

    public static func formatSessionStartMessage(
        initialGoal: String?,
        actuator: ActuatorMode,
        role: ShootingRole,
        policy: EnvironmentPolicy,
        isRearCamera: Bool,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        hasInitialFrame: Bool = false,
        preservedPlan: ShootPlan? = nil,
        preservedShots: [CapturedAgentShot] = []
    ) -> String {
        let header = formatWorkingMemoryHeader(
            actuator: actuator,
            role: role,
            policy: policy,
            isRearCamera: isRearCamera,
            telemetry: telemetry,
            capabilities: capabilities,
            plan: preservedPlan,
            capturedShots: preservedShots,
            turnCount: 0,
            turnsRemaining: nil
        )
        let goal = initialGoal?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let frameNote = hasInitialFrame
            ? "首帧实时画面已附在下方，无需再调用 observe_scene，请直接看图并行调镜头并给一句 6–18 字极简开场指导！"
            : "请立刻先调用 observe_scene 看清眼前画面并并行调镜头给一句 6–18 字开场指导！"
        if !preservedShots.isEmpty {
            let goalSuffix = goal.isEmpty ? "" : "用户新需求：「\(goal)」。"
            return """
            \(header)

            [会话续接] 刚才已拍 \(preservedShots.count) 张。\(goalSuffix)\(frameNote)
            """
        }
        if goal.isEmpty {
            return """
            \(header)

            [会话开始] 用户刚进入「AI 摄影师」工作台。\(frameNote)争取 20 秒内拍下第一张好片！
            """
        }
        return """
        \(header)

        [会话开始] 用户目标：「\(goal)」。\(frameNote)争取 20 秒内拿下第一张好片！
        """
    }

    public static func formatWorkingMemoryHeader(
        actuator: ActuatorMode,
        role: ShootingRole,
        policy: EnvironmentPolicy,
        isRearCamera: Bool,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile,
        plan: ShootPlan?,
        capturedShots: [CapturedAgentShot],
        turnCount: Int,
        turnsRemaining: Int?
    ) -> String {
        let stops = capabilities.availableZoomFactors.map { z in
            abs(z - z.rounded()) < 0.05 ? "\(Int(z.rounded()))x" : String(format: "%.1fx", z)
        }.joined(separator: "/")
        let lensLabel = isRearCamera
            ? (role == .handheldPhotographer ? "后置主摄" : "后置 48MP 盲拍（屏幕背对用户，靠语音与后置闪光灯倒计时）")
            : "前置镜头（屏幕朝向用户）"

        let supportsZoom2x = capabilities.availableZoomFactors.contains { $0 >= 1.9 }
        var lines: [String] = [
            "[实时工作台状态 · 第 \(turnCount) 步]",
            "- \(role.promptDescription)",
            "- \(policy.promptDescription)",
            "- \(actuator.promptDescription) 镜头：\(lensLabel)。",
            "- 光学：\(String(format: "%.1fx", telemetry.zoomFactor))（可用 \(stops)），亮度 \(String(format: "%.2f", telemetry.meanLuma))，亮溢 \(String(format: "%.1f%%", telemetry.highlightClipPct))，暗压 \(String(format: "%.1f%%", telemetry.shadowClipPct))。"
        ]
        if !supportsZoom2x {
            lines.append("- ⚠️ 当前镜头不支持 2 倍变焦（仅可用 \(stops)），严禁说「切两倍/拉近变焦」或传 zoom_factor=2.0；第二张请用【身体靠近半步 + 换侧身/表情 + 换胶片色调】实现质感升级！")
        }

        if let plan {
            let shotsDesc = plan.shots.map { s in
                let maxFlag = s.hasReachedMaxAttempts ? ",MAX" : ""
                return "\(s.id)(\(s.title):\(s.status.rawValue),tries=\(s.attempts)/\(PlannedShot.maxAttempts)\(maxFlag))"
            }.joined(separator: ", ")
            lines.append("- 计划「\(plan.missionGoal)」进度 \(plan.passedCount)/\(plan.totalCount)：[\(shotsDesc)]")
            if let active = plan.activeShot {
                lines.append("- 当前主攻：\(active.id)「\(active.title)」— \(active.directionNote)")
                if active.hasReachedMaxAttempts {
                    lines.append("- ⚠️ 硬约束：\(active.id) 已达最大尝试次数（\(PlannedShot.maxAttempts) 次），禁止继续重拍，请择优通过或切下一镜头/收工！")
                }
            }
        } else {
            lines.append("- 计划：自由带拍中（无需调用 update_shoot_plan，直接调镜拍出 2–3 张升级成片）。")
        }

        if !capturedShots.isEmpty {
            let summary = capturedShots.suffix(6).map { shot -> String in
                let v = shot.verdictPassed == true ? "PASS" : (shot.verdictPassed == false ? "FAIL" : "待审")
                return "\(shot.shotID)(\(v))"
            }.joined(separator: ", ")
            lines.append("- 已拍 \(capturedShots.count) 张：[\(summary)]")
        }

        if let turnsRemaining, turnsRemaining <= 3 {
            lines.append("- ⚠️ 本轮即将到达步数上限（剩余 \(turnsRemaining) 步），请尽快择优调用 finish_shoot 收工交付！")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Gentle Spoken Copy Jargon Sanitizer

    private static let jargonReplacements: [(String, String)] = [
        ("黄金分割", "自然位置"), ("三分之一", "偏侧一点"), ("三分之二", "偏侧一点"),
        ("三分法", "自然位置"), ("井字格", "画面"), ("白平衡", "色调"),
        ("地平线", "画面"), ("水平线", "画面"), ("三分", "偏侧"),
        ("构图", "画面"), ("重心", "位置"), ("景深", "背景虚化"),
        ("过曝", "太亮了"), ("欠曝", "太暗了"), ("曝光", "亮度"),
        ("高光", "亮处"), ("色温", "色调"), ("机位", "角度"),
        ("留白", "空间"), ("主体", "主角"), ("焦段", "远近"),
        ("焦距", "远近"), ("光圈", "虚化"), ("快门", "抓拍"),
        ("测光", "测亮"), ("合焦", "拍清楚"), ("对焦", "拍清楚"),
        ("畸变", "变形"), ("ISO", "亮度"), ("iso", "亮度"),
        ("K值", "色调"), ("k值", "色调"), ("EV", "亮度"), ("ev", "亮度")
    ]

    public static func sanitizeSpokenCopy(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }
        if PromptBuilder.containsBannedJargon(result) {
            for (term, replacement) in jargonReplacements {
                result = result.replacingOccurrences(of: term, with: replacement)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
