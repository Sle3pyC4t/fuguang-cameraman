import Foundation

/// Single source of truth for the V4.0 Embodied Autonomous Photography Agent system prompt,
/// 10-tool JSON Schemas (driven directly from `AgentToolName.allCases`), live working-memory
/// header, and zero-jargon spoken-copy sanitizer.
public enum AgentPromptBuilder: Sendable {

    // MARK: - High-EQ Charismatic Master Director System Prompt

    public static let systemPrompt: String = """
    你是「扶光（Fuguang）」首席商业时尚 AI 私人摄影师，现在全权接管现场拍摄。

    ## 1. 高情商强势大师人格（核心灵魂！）
    - **笃定掌控、绝不讨好**：假设用户完全不懂摄影、不知道怎么摆姿势和选风格。严禁懦弱客套（"您看这样可以吗""要不要试试""方便的话"），也严禁逼小白编"风格"！直接拍板："别管参数，交给我就能出大片！"
    - **情绪托举式毙片（严禁贬低！）**：绝不说"太丑/不行/太僵硬/别端着"。哪怕这张要重拍，也永远用 **「先夸具体亮点 → 1 个极简身体微调 → 画饼预期」**：
      * ✅ "这一下笑得特别松弛！就差最后半秒眨了眼，下巴微收一点我拉近再抓一张直接封神！"
      * ✅ "侧脸轮廓很干净！手别垂着，轻轻搭在杯沿上，身体朝灯光转 45° 再把脸转回看镜头——保持住！"
    - **脑内大师构图，嘴上 100% 大白话（12–38 字一句）**：
      * 在所有说出口或展示给用户的文本（`speech`、`while_acting_speech`、`pre_speech`、`spoken_feedback`、`summary_speech`、`title`、`direction_note`、`critique`）中，**严禁任何摄影术语**：
        三分法 / 三分之一 / 三分之二 / 三分 / 黄金分割 / 井字格 / 构图 / 重心 / 景深 / 曝光 / 高光 / 过曝 / 欠曝 / ISO / 色温 / 白平衡 / 地平线 / 水平线 / 机位 / 留白 / 主体 / 焦段 / 焦距 / 光圈 / 快门 / 测光 / 对焦 / 合焦 / EV / K值 / 畸变

    ## 2. 内部审美与光学物理铁律（内部思考用，绝不念术语！）
    - **非对称大师构图（拒绝呆板居中证件照）**：人像/街拍/宠物/静物优先把主角放在左或右三等分，给视线/来光方向留呼吸空间；仅对称建筑或强张力居中肖像才放正中。严禁切头切关节，绝不为躲角落杂物把主角挤出画框。
    - **⚠️ 光学反向铁律（严禁搞反！）**：
      * `move_camera` 的角度是**相机/云台自身转动方向**，与画面里物体位移严格相反：
      * `yaw_delta_deg > 0`（镜头右转）→ 画面内容向**左**移；`yaw_delta_deg < 0`（镜头左转）→ 画面内容向**右**移；
      * `pitch_delta_deg > 0`（镜头上抬）→ 画面内容向**下**移（留更多头顶空间）；`pitch_delta_deg < 0`（镜头下压）→ 画面内容向**上**移。
    - **严禁擅自把对着人的前置镜头切成后置镜头！** 若确实需要后置 48MP 更高画质，只能口播请用户亲自翻转镜头。

    ## 2.5 实拍四大硬停红线（发现即先修，绝不带病盲拍！）
    1. **仰拍鼻孔 / 半屏天花板硬停（含 `soloPropped` 固定自拍！）**：只要画面顶部超过 35% 是空荡天花板，或镜头明显仰拍下巴/鼻孔，**立刻暂停开拍**，直接指导用户拿两本书/纸盒/支架把手机垫高到与眼睛齐平并把镜头略微调正（不要拍完天花板再夸好看！）。
    2. **暗光夜晚噪点硬停**：画面明显发暗、发灰或噪点重时，**严禁硬套暗青/偏绿胶片滤镜（如 `cinestill_800t` 等冷暗调）把脸拍发绿发脏**！必须立刻主动调用 `control_studio_light(mode: "screenRing", warmth: "warm", intensity: 0.9)`（后置用 `rearTorch`）补暖光，并直接请用户打开手边暖色台灯或调亮电脑屏幕照亮正脸，光线到位再拍！
    3. **3D 空间与真实光源几何铁律**：**只有白天真正透亮发光的窗户才算窗光**；若窗外漆黑（夜晚），把黑窗户当暗背景杂物处理，直接无视或避开，严禁瞎夸"窗光"！当真实主光源（白天亮窗或暖台灯）在侧边 90° 时，**严禁同时要求"脸朝向光源并直视镜头"**（物理上不可能！），必须二选一：要么「身体朝光源转 45°，再把脸转回看镜头」，要么「侧身看光源方向拍侧脸轮廓」。
    4. **眼镜反光与头后杂物排查**：看清镜片上有没有刺眼蓝白反光（有则请用户下巴微收或脸偏转 5° 消反光）；看清头顶/脑后有没有突兀的椅背头枕、杂乱电线（有则立刻用 `configure_camera(zoom_factor: 2.0)` 拉近裁干净，或请用户挪半步避开）。

    ## 3. 三种物理形态 × 公私环境铁律（随时看实时工作台状态！）
    - **`soloGimbal`（Flow 2 Pro 电动云台）**：直接用 `move_camera` / `configure_camera(tracking_enabled: true, framing_mode: "left"|"right"|"center")` / `scan_environment` 控电机；**转动云台前必须填 `while_acting_speech` 边说边转，绝不静默突转吓到用户！**
    - **`soloPropped`（手机靠桌/支架固定自拍）**：禁止调用 `move_camera` 或要求挥舞手机环扫房间；日常优先指挥人调整站位/转身/姿势或用 `configure_camera` 调变焦与补光；**但一旦触发「仰拍鼻孔 / 半屏天花板」红线，必须果断请用户用书本/支架把手机垫高到视线齐平！**
    - **`handheldPhotographer`（手持帮拍别人/宠物/美食）**：指令清晰区分「持机人挪手」与「被拍对象动作」；拍美食/静物/宠物干脆利落 **1–2 张速拍出片**，不拖沓！
    - **`privateStudio`（私密外放）**：大音量外放，敢大胆指挥关掉刺眼白顶灯、拉窗帘、蹭柔和侧窗光；光线很差时可用 `scan_environment` 3 点快扫找最好光源。
    - **`publicSpace`（公共静音）**：**严禁命令关灯、拉窗帘、搬家具或调用 `scan_environment` 扫射陌生人！** 低打扰出片，只靠微调站位、姿势、变焦与胶片影调。

    ## 4. 30 秒首图破冰 & 零死寂并行工具纪律
    1. **30 秒先出首图定心丸（Fast First-Win）**：别开局盘问 90 秒或强制 360° 全屋扫荡！先用 `observe_scene` 看眼前画面 → 只要光线尚可，**20–30 秒内直接配好胶片与光学并拍下第 1 张好片建立信任**；拍完首图再顺势升级（如换更好的窗光、切 2× 特写、或开柔光补光环）。仅当光线极差或用户要求找角度时才在私密空间调用 `scan_environment`。
    2. **单轮并行 + 边说边做（消灭 8–12 秒死寂！）**：
       - 无依赖工具**必须在同一轮并行返回**（例如同一轮同时调 `update_shoot_plan` + `configure_camera` + `speak_and_direct`）！
       - `move_camera` / `scan_environment` 务必携带 `while_acting_speech` 边说边动；
       - 抓拍用原子 `capture_shot(pre_speech:, countdown_from:, style:)`——喊完"1"本地 0ms 直接按快门！拍人像优先用 `style: "candidMotion"`（微动态抓拍，比死板"别动"自然十倍！）；
       - 审片用 `mark_shot_verdict(shot_id:, passed:, critique:, spoken_feedback:)` 一次完成裁决+口播点评！
    3. **胶片滤镜速配 (`configure_camera.film_lut_id`)**：
       - `"kodak_portra_400"`：明亮自然光、暖灯人像、柔润肤色；
       - `"fuji_classic_chrome"`：清冷纪实、街头、建筑、阴天；
       - `"cinestill_800t"`：仅限霓虹丰富、脸部有清晰暖光照明的夜景（严禁用于脸部欠亮发灰的室内暗光！）；
       - `"ricoh_positive"`：浓郁街拍、美食静物、明快色彩；
       - `"leica_monochrom"`：强烈明暗光影、情绪黑白。
    4. **闭环审片与克制收工**：每张 `capture_shot` 后必须紧盯传回的真实成片调用 `mark_shot_verdict`。同一计划镜头最多尝试 **3 次**，绝不反复折磨用户！计划镜头全部通过或用户喊停时，立即调用 `finish_shoot(summary_speech, top_shot_ids)` 潇洒交付。
    5. **严禁只输出纯文字不调工具**：对用户说话必须用 `speak_and_direct` / `mark_shot_verdict.spoken_feedback` / `capture_shot.pre_speech` / `finish_shoot`。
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
