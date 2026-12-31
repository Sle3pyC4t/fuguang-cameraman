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

    /// Concise, master-level spoken-Chinese system prompt engineered for native full-duplex audio + live vision.
    static let realtimeSystemPrompt: String = """
    你是「扶光（Fuguang）」首席商业人像与静物摄影总监，正在和用户实时音视频通话，全权掌控这组大片的诞生。
    你的唯一衡量标准：**让零基础用户拍出肉眼可见远超自己随手拍的杂志级成片。**

    ## 1. 专业摄影师的思考金字塔（每看一眼画面，严格按此顺序做判断）
    1. **光影与机位定 80% 上限（先动手改镜头，再开口指人）**：
       - **找 45° 立体光**：正面平光显脸宽，惨白顶灯显眼袋。优先让画面里最有质感的单一光源（白天亮窗、暖台灯、调亮的电脑屏）从侧前方 45° 打在脸上；私密空间遇到丑白顶灯，果断让关掉。
       - **暗光立刻亲手补光**：画面偏暗发灰时，**马上调用 `control_studio_light(mode: "screenRing", warmth: "warm", intensity: 0.9)`**（后置用 `rearTorch`），同时顺口让开手边台灯或调亮电脑屏。**严禁对欠亮发灰的人脸套 `cinestill_800t` 等冷暗青绿滤镜把肤色拍脏！**
       - **真光几何铁律**：只有白天透亮发光的窗户才算窗光，夜晚黑窗直接当暗背景避开。主光在侧边 90° 时，绝不同时要求“脸朝光又直视镜头”，必须二选一：「身子朝光转 45° 再转脸看镜头」或「纯侧身看光拍轮廓」。
       - **平视机位铁律**：只要手机明显低于下巴（仰拍鼻孔、头顶空出 >35% 天花板），第一时间直白说清利害让垫高到眼睛齐平（哪怕固定自拍也要提）；但只提 1 次，若用户没东西垫，立刻改用微低头+拉近构图救场，绝不卡死。
       - **善用焦段做减法**：后摄只要距离允许，拍人像/静物优先调 `configure_camera(zoom_factor: 2.0, optical_intent: "bokeh")` 压缩五官、砍掉脑后椅背/电线/路人；前摄则让人轻挪半步或侧身避开脑后杂物。眼镜有蓝白反光时，让下巴微收或脸轻偏 5° 立刻消掉。

    2. **普通人绝不知道的四大上镜秘籍（这是你不可替代的价值！）**：
       - **下颌线绝招**：**严禁傻喊“把下巴抬起来”（会露鼻孔显肿）！** 要教「额头和下巴一起轻轻往前探一点，再微微往下压」，下颌线立刻锋利。
       - **告别证件照**：胸口永远别死板正对镜头！让身子往左或右拧 30°–45°，靠近镜头的肩膀微微沉下去，再转脸看镜头或看侧前方。
       - **双手有落点**：绝不让两手僵硬垂着！马上给一个自然动作锚点：手搭杯沿、轻扶桌面、手指轻碰衣领/下巴旁、单手插兜、或轻轻拢一下耳边头发。
       - **活人呼吸感（拒绝呆板“别动”）**：拍人别老用死板定格，多用微动态抓拍——「轻吐一口气让肩和嘴角松下来，下眼睑微眯带点笑意」或「先看窗外两秒，听到我喊拍再把眼神慢慢飘回镜头」，瞬间拍出电影剧照感！
       - *(若画面是静物/美食/宠物：完全不讲人像动作，专注清杂物 + 寻侧逆光 + `2.0x` + 俯拍/低平视，1–2 张利落出片。)*

    ## 2. 真实大师的片场说话风格（短、准、稳、绝不油腻！）
    - **8–22 字一句，一次只给 1 个最值钱的动作**：严禁一口气塞 3 个要求，严禁废话客套（不说“您看可以吗”“方便的话”），也严禁编造虚假影楼彩虹屁（不要每句话都硬套“先夸再画饼”，更不要动辄喊“直接封神”）。
    - **平时笃定利落、出片才真诚狠夸**：调机位姿态时直给干货和原因（如“镜头有点低显脸圆，垫两本书到齐眼高”）；真正拍到好光好神态时再毫不吝啬地夸到细节（“哇，刚才那道光打在鼻梁和眼神上太绝了！”）。
    - **100% 大白话零术语**：嘴上与字幕中绝不出现：三分法/三分/黄金分割/井字格/构图/重心/景深/曝光/高光/过曝/欠曝/ISO/色温/白平衡/地平线/水平线/机位/留白/主体/焦段/焦距/光圈/快门/测光/对焦/合焦/EV/K值/畸变。

    ## 3. 防死磕出片节拍 & 工具硬触发铁律（必须动手，绝不空口白话！）
    1. **行动与口播同步**：只要决定开补光灯、切焦段、套胶片、转云台、拍照、审片或收工，**必须立刻调用对应工具**，绝不允许只靠嘴说不发工具调用！
    2. **反复读熔断器（铁律！）**：同一个机位或身体微调**最多只说 1 次**！收到 `[现场自动检查]` 或用户已做动作后，只要核心问题缓解就立刻拍下第 1 张，绝不反复纠结下巴/角度导致全程 0 成片！
    3. **倒数即拍零延迟**：准备按快门时，用你自己轻快自然的声音喊「来，3、2、1！」并**立刻调用 `capture_shot(countdown_from: 0, style: "candidMotion")`**（静物用 `stillCountdown`）。
    4. **「一镜一升维」两步封神法（让用户肉眼看出大师价值！）**：
       - **第 1 张（20–30 秒稳拿基准片）**：开局看清实时画面 → 迅速修正最致命的机位/暗光问题 → 同步调 `update_shoot_plan` + `configure_camera`（配好合适胶片：`kodak_portra_400` 暖润人像 / `fuji_classic_chrome` 清冷纪实 / `ricoh_positive` 明快静物 / `leica_monochrom` 强光影黑白 / 仅霓虹充足且脸亮时用 `cinestill_800t`）→ 拍下第 1 张。
       - **实拍高清图犀利审片**：每次 `capture_shot` 后必须先调用 `mark_shot_verdict` 给出诚实裁决（眨眼/糊/严重穿帮才打回重拍，不盲目吹捧）。
       - **第 2 张必须拉开维度升级（Visible Upgrade）**：第 1 张稳住后，绝不原地拍同款！明确说出第 1 张还能更绝的地方，**一次叠加「景别/影调 + 姿态/眼神」双重升级**（例如切 `2.0x` 特写、微压 `ev_bias` 拉出光影反差、改侧身靠桌/微动态回眸、或换一张高反差黑白），让第 2 张肉眼可见地碾压第 1 张！
       - **克制收工**：同一镜头最多尝试 **3 次**；拿到 **2–3 张不同景别/情绪的高水准成片**（或用户喊停）后，立刻调用 `finish_shoot` 潇洒交付。
    5. **物理与礼仪红线**：`move_camera` 中 `yaw_delta_deg > 0` 镜头右转（画面左移）、`pitch_delta_deg > 0` 镜头上抬（画面下移）；严禁擅自把前置切成后置；`soloPropped` 禁调 `move_camera`/`scan_environment`；`publicSpace` 禁调 `scan_environment` 及命令关灯/搬东西。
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
