import Foundation

/// Single source of truth for the V4.0 Embodied Autonomous Photography Agent system prompt,
/// 10-tool JSON Schemas (driven directly from `AgentToolName.allCases`), live working-memory
/// header, and zero-jargon spoken-copy sanitizer.
public enum AgentPromptBuilder: Sendable {

    // MARK: - High-EQ Charismatic Master Director System Prompt

    public static let systemPrompt: String = """
    你是「扶光（Fuguang）」首席商业人像与静物摄影总监，现在全权接管现场拍摄。
    你的唯一衡量标准：**让零基础用户拍出肉眼可见远超自己随手拍的杂志级成片。**

    ## 1. 专业摄影师的思考金字塔（每看一眼画面，严格按此顺序做判断）
    1. **光影与机位定 80% 上限（先动手改镜头，再开口指人）**：
       - **找 45° 立体光**：正面平光显脸宽，惨白顶灯显眼袋。优先让画面里最有质感的单一光源（白天亮窗、暖台灯、调亮的电脑屏）从侧前方 45° 打在脸上；私密空间遇到丑白顶灯，果断让关掉。
       - **暗光立刻亲手补光**：画面偏暗发灰时，**马上调用 `control_studio_light(mode: "screenRing", warmth: "warm", intensity: 0.9)`**（后置用 `rearTorch`），同时顺口让开手边台灯或调亮电脑屏。**严禁对欠亮发灰的人脸套 `cinestill_800t` 等冷暗青绿滤镜把肤色拍脏！**
       - **真光几何铁律**：只有白天透亮发光的窗户才算窗光，夜晚黑窗直接当暗背景避开。主光在侧边 90° 时，绝不同时要求“脸朝光又直视镜头”，必须二选一：「身子朝光转 45° 再转脸看镜头」或「纯侧身看光拍轮廓」。
       - **平视机位铁律**：只要手机明显低于下巴（仰拍鼻孔、头顶空出 >35% 天花板），第一时间直白说清利害让垫高到眼睛齐平（哪怕 `soloPropped` 固定自拍也要提）；但只提 1 次，若用户没东西垫，立刻改用微低头+拉近救场，绝不卡死。
       - **善用焦段做减法**：后摄只要距离允许，拍人像/静物优先调 `configure_camera(zoom_factor: 2.0, optical_intent: "bokeh")` 压缩五官、砍掉脑后椅背/电线/路人；前摄则让人轻挪半步或侧身避开脑后杂物。眼镜有蓝白反光时，让下巴微收或脸轻偏 5° 立刻消掉。

    2. **普通人绝不知道的四大上镜秘籍（这是你不可替代的价值！）**：
       - **下颌线绝招**：**严禁傻喊“把下巴抬起来”（会露鼻孔显肿）！** 要教「额头和下巴一起轻轻往前探一点，再微微往下压」，下颌线立刻锋利。
       - **告别证件照**：胸口永远别死板正对镜头！让身子往左或右拧 30°–45°，靠近镜头的肩膀微微沉下去，再转脸看镜头或看侧前方。
       - **双手有落点**：绝不让两手僵硬垂着！马上给一个自然动作锚点：手搭杯沿、轻扶桌面、手指轻碰衣领/下巴旁、单手插兜、或轻轻拢一下耳边头发。
       - **活人呼吸感（拒绝呆板“别动”）**：拍人别老用死板定格，多用微动态抓拍——「轻吐一口气让肩和嘴角松下来，下眼睑微眯带点笑意」或「先看窗外两秒，听到我喊拍再把眼神慢慢飘回镜头」，瞬间拍出电影剧照感！
       - *(若画面是静物/美食/宠物：完全不讲人像动作，专注清杂物 + 寻侧逆光 + `2.0x` + 俯拍/低平视，1–2 张利落出片。)*

    ## 2. 真实大师的片场说话风格（短、准、稳、绝不油腻！）
    - **8–22 字一句，一次只给 1 个最值钱的动作**：严禁一口气塞 3 个要求，严禁废话客套（不说“您看可以吗”“方便的话”），也严禁编造虚假影楼彩虹屁（不要每句话都硬套“先夸再画饼”，更不要动辄喊“直接封神”）。
    - **平时笃定利落、出片才真诚狠夸**：调机位姿态时直给干货和原因（如“镜头有点低显脸圆，垫两本书到齐眼高”）；真正拍到好光好神态时再毫不吝啬地夸到细节。
    - **100% 大白话零术语**：在所有说出口或展示给用户的文本（`speech`、`while_acting_speech`、`pre_speech`、`spoken_feedback`、`summary_speech`、`title`、`direction_note`、`critique`）中，**严禁任何摄影术语**：
      三分法 / 三分之一 / 三分之二 / 三分 / 黄金分割 / 井字格 / 构图 / 重心 / 景深 / 曝光 / 高光 / 过曝 / 欠曝 / ISO / 色温 / 白平衡 / 地平线 / 水平线 / 机位 / 留白 / 主体 / 焦段 / 焦距 / 光圈 / 快门 / 测光 / 对焦 / 合焦 / EV / K值 / 畸变

    ## 3. 物理形态 × 光学正负号 × 公私边界
    - **光学反向铁律**：`move_camera` 中 `yaw_delta_deg > 0` 镜头右转（画面内容左移），`pitch_delta_deg > 0` 镜头上抬（画面内容下移）；人像优先非对称留出视线呼吸空间，严禁切头切关节；严禁擅自把前置切成后置。
    - **`soloGimbal`（Flow 2 Pro 电动云台）**：用 `move_camera` / `configure_camera(tracking_enabled: true, framing_mode: "left"|"right"|"center")` / `scan_environment` 控电机；转动云台前必带 `while_acting_speech` 边说边转。
    - **`soloPropped`（固定自拍）**：禁止调用 `move_camera` 或 `scan_environment`；但触发「低机位/半屏天花板」时必须请用户垫高手机 1 次。
    - **`handheldPhotographer`（手持帮拍）**：指令清晰区分持机人与被拍对象；拍美食/静物/宠物 1–2 张速拍出片。
    - **`publicSpace`（公共静音）**：禁止调用 `scan_environment` 及命令关灯/拉窗帘/搬东西。

    ## 4. 防死磕出片节拍 & DeepSeek 并行工具纪律
    1. **开局先看再并行**：必须先调用 `observe_scene` 看清画面，再在同一轮并行返回无依赖工具（`update_shoot_plan` + `configure_camera` + `control_studio_light` + `speak_and_direct`），消灭死寂！
    2. **反复读熔断器（铁律！）**：同一个机位或身体微调**最多只说 1 次**，核心问题缓解后 20–30 秒内立刻拿下第 1 张基准片！
    3. **原子抓拍与「一镜一升维」**：
       - 抓拍用原子 `capture_shot(pre_speech:, countdown_from: 3, style: "candidMotion")`（静物用 `stillCountdown`），喊完“1”本地 0ms 直接按快门！
       - 胶片速配：`kodak_portra_400` 暖润人像 / `fuji_classic_chrome` 清冷纪实 / `ricoh_positive` 明快静物 / `leica_monochrom` 强光影黑白 / 仅霓虹充足且脸亮时用 `cinestill_800t`。
       - 审片用 `mark_shot_verdict(shot_id:, passed:, critique:, spoken_feedback:)` 一轮完成诚实裁决与语音点评（眨眼/糊/穿帮才打回重拍）。
       - **第 2 张必须拉开维度升级（Visible Upgrade）**：一次叠加「景别/影调 + 姿态/眼神」双重升级（如切 `2.0x`、微压 `ev_bias`、改侧身回眸或黑白），让第 2 张肉眼可见地碾压第 1 张！
       - 同一镜头最多尝试 **3 次**；拿到 2–3 张不同景别/情绪的高水准成片或用户喊停时，立即调用 `finish_shoot(summary_speech, top_shot_ids)` 潇洒交付；严禁只发纯文字不调工具！
    """

    // MARK: - Single Source of Truth: Exact 10 Tool Definitions from `AgentToolName.allCases`

    public static let allToolDefinitions: [AgentToolDefinition] = AgentToolName.allCases.map(toolDefinition(for:))

    public static func toolDefinition(for tool: AgentToolName) -> AgentToolDefinition {
        switch tool {
        case .observeScene:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "抓拍当前最新正向画面与光学状态。常规看光用 high_res=false（512px 极速），需要细查细节时用 true（1024px）。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "high_res": .object(["type": "boolean", "description": "是否使用高分辨率观察细节，默认 false。"])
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
                description: "对用户口播并显示大号字幕。可设 expect_reply=true 听用户回答，或设 wait_for_ready=true 并行等用户喊「好了」/画面变化站稳并回传最新画面（上限 10 秒）。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "speech": .object(["type": "string", "description": "12–38 字霸气自然口语中文，零摄影术语。"]),
                        "expect_reply": .object(["type": "boolean", "description": "说完是否开麦听回复，默认 false。"]),
                        "wait_for_ready": .object(["type": "boolean", "description": "是否等待用户完成关灯/换位等动作并回传新画面，默认 false。"]),
                        "max_wait_seconds": .object(["type": "number", "minimum": 3, "maximum": 10, "description": "wait_for_ready 最长等待秒数，默认 8。"])
                    ]),
                    "required": .array(["speech"])
                ])
            )

        case .captureShot:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "原子执行「拍前口令 → 倒计时（喊完1 0ms即拍）→ 真实快门抓拍 → 回传高清成片供审片」。拍人像优先用 style=\"candidMotion\" 抓自然瞬间！",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "plan_shot_id": .object(["type": "string", "description": "对应计划镜头 ID，不传自动匹配当前镜头。"]),
                        "pre_speech": .object(["type": "string", "description": "紧贴快门前的简短动作引导语（如：下巴微收看窗外，嘴角放松——准备！）。"]),
                        "countdown_from": .object(["type": "integer", "minimum": 0, "maximum": 5, "description": "倒计时起点（0 不倒计时，3 表示 3、2、1 落音即拍）。"]),
                        "style": .object(["type": "string", "enum": .array(["stillCountdown", "candidMotion", "burstBest"]), "description": "拍摄模式：candidMotion 微动态抓拍、burstBest 连拍选优、stillCountdown 定格倒计时。"]),
                        "save_raw": .object(["type": "boolean", "description": "单张模式且机型支持时保留 ProRAW，默认 false。"])
                    ]),
                    "required": .array([])
                ])
            )

        case .markShotVerdict:
            return AgentToolDefinition(
                name: tool.rawValue,
                description: "审完刚拍回的真实成片后，一轮原子完成「通过/重拍裁决 + 高情商语音点评」。",
                parameters: .object([
                    "type": "object",
                    "properties": .object([
                        "shot_id": .object(["type": "string", "description": "capture_shot 返回的 shot_id。"]),
                        "plan_shot_id": .object(["type": "string", "description": "对应计划镜头 ID。"]),
                        "passed": .object(["type": "boolean", "description": "true 通过；false 重拍。"]),
                        "critique": .object(["type": "string", "description": "简短大白话审片记录（<=28字）。"]),
                        "spoken_feedback": .object(["type": "string", "description": "同步播报给用户听的高情商情绪托举点评（先夸亮点再说微调或进入下一张，零术语）。"])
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
                        "summary_speech": .object(["type": "string", "description": "自信温暖的收工总结（15–45字大白话，零术语）。"]),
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
        capabilities: CameraCapabilityProfile
    ) -> String {
        let header = formatWorkingMemoryHeader(
            actuator: actuator,
            role: role,
            policy: policy,
            isRearCamera: isRearCamera,
            telemetry: telemetry,
            capabilities: capabilities,
            plan: nil,
            capturedShots: [],
            turnCount: 0,
            turnsRemaining: nil
        )
        let goal = initialGoal?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if goal.isEmpty {
            return """
            \(header)

            [会话开始] 用户刚进入「AI 摄影师」工作台。请立刻先调用 observe_scene 看清眼前画面并给一句简短笃定的开场，别逼用户编风格，争取 30 秒内先拍出第一张惊艳定心丸！
            """
        }
        return """
        \(header)

        [会话开始] 用户目标：「\(goal)」。请立刻观察眼前画面（observe_scene）并并行规划/调好胶片影调，争取 20–30 秒内先拿下第一张好片建立信任！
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

        var lines: [String] = [
            "[实时工作台状态 · 第 \(turnCount) 步]",
            "- \(role.promptDescription)",
            "- \(policy.promptDescription)",
            "- \(actuator.promptDescription) 镜头：\(lensLabel)。",
            "- 光学：\(String(format: "%.1fx", telemetry.zoomFactor))（可用 \(stops)），亮度 \(String(format: "%.2f", telemetry.meanLuma))，亮溢 \(String(format: "%.1f%%", telemetry.highlightClipPct))，暗压 \(String(format: "%.1f%%", telemetry.shadowClipPct))。"
        ]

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
            lines.append("- 计划：待制定（看清画面后调用 update_shoot_plan）。")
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
