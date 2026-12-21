import Foundation

/// 第 329 条（2.0 子代理）：主 AI 用的 load_subagent_skill、delegate_tasks、message_subagent、close_subagents，
/// 子代理用的 ask_main。执行在 `ChatStore+Subagents.swift`（要动对话、发请求，不在 `ToolExecutor` 里）。
extension ToolDefinition {
    static let loadSubagentSkill = ToolDefinition(
        name: "load_subagent_skill",
        description: "读取子代理技能：调用后 App 给你加上派子代理的工具（delegate_tasks 派活、message_subagent 追问、stop_subagents 停下、close_subagents 关掉），并在结果里给出使用规则。活很大、能拆成几块互不依赖可以同时做时才读；工具列表里已经有 delegate_tasks 就不用再读。",
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": .object([
                    "type": .string("string"),
                    "description": .string("打算派子代理做什么，一句话。只记在档案里，不给用户看。")
                ])
            ]),
            "required": .array([.string("purpose")]),
            "additionalProperties": .bool(false)
        ]
    )

    static let delegateTasks = ToolDefinition(
        name: "delegate_tasks",
        description: "派子代理并行干活。一次可以派多个，最多同时 5 个在干，多的排队。派完马上返回，子代理在后台做；做完 App 单独发给你一条 [子代理汇报]（report 选全部结束一起交，还是做完一个交一个）。每个任务的 brief 要写清楚：做什么、做到哪一步算完、边界（不能碰什么）、交回格式。",
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": purposeParameter,
                "user_message": userMessageParameter,
                "tasks": .object([
                    "type": .string("array"),
                    "minItems": .number(1),
                    "description": .string("要派的任务，一项一个子代理。"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "title": .object([
                                "type": .string("string"),
                                "description": .string("很短的名字，10 个字以内，用户在界面上看到的就是它。"),
                                "maxLength": .number(20)
                            ]),
                            "brief": .object([
                                "type": .string("string"),
                                "description": .string("完整的任务说明：要做什么（目标、背景、已知信息原样写进去）、做到哪一步算完、边界（能碰什么、不能碰什么）、最后一条回复的格式。子代理只看得到这段。")
                            ]),
                            "tools": .object([
                                "type": .string("array"),
                                "items": .object([
                                    "type": .string("string"),
                                    "enum": .array(SubagentToolTier.allCases.map { .string($0.rawValue) })
                                ]),
                                "description": .string("选填。按需给的工具：browser 浏览器、conversation_search 搜旧对话、reminders 提醒事项和闹钟、ssh 连服务器。不填就都给；文件、代码执行、查记录、读长期记忆、问主 AI 一直有。")
                            ]),
                            "model": .object([
                                "type": .string("string"),
                                "description": .string("选填。子代理用的模型，能填什么见 load_subagent_skill 的结果；不填和你用同一个。")
                            ]),
                            "context": .object([
                                "type": .string("string"),
                                "enum": .array([.string("brief"), .string("full")]),
                                "description": .string("选填。brief（默认）：只带任务说明；full：再带上你和用户的整段对话（文字），费 token，真需要才用。")
                            ])
                        ]),
                        "required": .array([.string("title"), .string("brief")]),
                        "additionalProperties": .bool(false)
                    ])
                ]),
                // 第 337 条（12-14 用户："可以做完一个汇报一个 也可以完成了一起汇报 叫主代理决定就行"）。
                "report": .object([
                    "type": .string("string"),
                    "enum": .array([.string("all"), .string("each")]),
                    "description": .string("选填。all（默认）：这次派的全部结束后一起交回；each：每个做完就交回一次（想先拿到快的结果时用）。")
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("tasks")]),
            "additionalProperties": .bool(false)
        ]
    )

    static let messageSubagent = ToolDefinition(
        name: "message_subagent",
        description: "给一个已经交回结果、还开着的子代理发话（追问、让它接着做、改一下）。发完马上返回，它做完 App 用一条 [子代理汇报] 把回答交给你。被关掉的（包括 5 分钟没用 App 自动关的）不能再发，要的话重新派。",
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": purposeParameter,
                "user_message": userMessageParameter,
                "subagent": .object([
                    "type": .string("string"),
                    "description": .string("子代理编号，派活结果里的 subagent_id，例如 sa_2，原样填写。")
                ]),
                "message": .object([
                    "type": .string("string"),
                    "description": .string("要对它说的话，和写任务说明一样说清楚要什么、交回什么。")
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("subagent"), .string("message")]),
            "additionalProperties": .bool(false)
        ]
    )

    static let closeSubagents = ToolDefinition(
        name: "close_subagents",
        description: "关掉用完了的子代理。关掉以后不能再给它发话，它的记录照样留着。",
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": purposeParameter,
                "user_message": userMessageParameter,
                "subagents": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string("要关的子代理编号，例如 [\"sa_1\", \"sa_3\"]；填 [\"all\"] 关掉这个对话里所有开着的。")
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("subagents")]),
            "additionalProperties": .bool(false)
        ]
    )

    /// 第 337 条（12-14 用户："子代理可以手动停下 也可以主代理停下"）：主 AI 停子代理。
    static let stopSubagents = ToolDefinition(
        name: "stop_subagents",
        description: "停下还在干活或排着的子代理：用户让你别做了、方向错了、不再需要时用。你停的不会再交回结果；做到一半的留在它的记录里，没关掉的可以用 message_subagent 让它接着做。",
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": purposeParameter,
                "user_message": userMessageParameter,
                "subagents": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string("要停的子代理编号，例如 [\"sa_1\"]；填 [\"all\"] 停下这个对话里所有还在干活和排着的。")
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("subagents")]),
            "additionalProperties": .bool(false)
        ]
    )

    /// 子代理用：问主 AI（12-13 用户："问用户可以这样叫他问主代理 为了这个新建一个工具 主代理拿不准再问用户"）。
    static let askMain = ToolDefinition(
        name: "ask_main",
        description: "问派你来的主 AI 一个问题：任务说明不清楚，或者要做的决定超出说明的范围时用。主 AI 看得到它和用户的整段对话，拿不准会去问用户。能自己判断的别问，一次把要问的问全。",
        parameters: [
            "type": .string("object"),
            "properties": .object([
                "purpose": purposeParameter,
                "user_message": userMessageParameter,
                "question": .object([
                    "type": .string("string"),
                    "description": .string("要问的问题，写清楚背景、你卡在哪、有哪几种做法。")
                ])
            ]),
            "required": .array([.string("purpose"), .string("user_message"), .string("question")]),
            "additionalProperties": .bool(false)
        ]
    )

    /// 主 AI 读过技能以后给的四个（第 337 条加了 stop_subagents）。
    static let subagentTools: [ToolDefinition] = [delegateTasks, messageSubagent, closeSubagents, stopSubagents]
    static let subagentToolNames: Set<String> = [
        loadSubagentSkill.name, delegateTasks.name, messageSubagent.name, closeSubagents.name, stopSubagents.name, askMain.name
    ]

    /// 读子代理技能时随结果给的规则（模型那一条按设置另写，见 `ChatStore.subagentModelRule`）。
    static let subagentSkillRules = """
        什么时候派：活很大、能拆成几块互不依赖、可以同时做的（分头查资料、分别处理几份文件、几个方向各试一遍）。小事、一两步就能做完的、前后一步扣一步的，自己做，不要派。
        怎么派：delegate_tasks 一次可以派多个，最多同时 5 个在干，多的排队。派完马上返回，子代理在后台做：你还有别的事就接着做；没有就简短告诉用户已经派出去、结束这一轮，用户这期间可以接着和你说话。report 选交回方式：all（默认）这次派的全部结束后一起交，each 每做完一个交一次。交回时 App 单独发给你一条以 [子代理汇报] 开头的消息（不是用户说的话，用户看不到原文，只看到一行"子代理交回了结果"），收到再汇总、追问或接着派；你正在回答时到的，等你这一轮答完再交。
        子代理看不到你和用户的对话（context 填 full 才带上整段对话的文字），它只知道你写的 brief。brief 一定要写清楚：
        1. 要做什么：目标、背景、已经知道的信息（文件名、网址、关键数字、用户的原话要求原样写进去），不要只写“按刚才说的做”。
        2. 做到哪一步算完：交付什么、做到什么程度就停，别让它无限扩展。
        3. 边界：能碰什么、不能碰什么（哪些文件不许改不许删、不许提交表单、不许发消息、不许花钱、不许改服务器配置等），几个子代理之间别让它们改同一个文件。
        4. 交回格式：最后一条回复写什么、怎么排（例如先一句结论，再列要点和出处；要产出文件就写进文件夹并在回复里写文件名）。
        title 写一个很短的名字（10 个字以内），用户在界面上看到的就是它。
        工具：文件（读写改删移）、代码执行、查以前的记录、读长期记忆、问主 AI（ask_main）子代理一直有；tools 里按需给：browser（浏览器）、conversation_search（搜旧对话）、reminders（提醒事项和闹钟）、ssh（连服务器）。不填 tools 就都给；只给这件事真用得到的。子代理不能再派子代理、不能改长期记忆、不能直接问用户（它用 ask_main 问你，你拿不准再用 ask_user 问用户）。
        context：默认 brief（只带任务说明，省 token）；要它了解整段对话才填 full。
        交回以后：结果里每个子代理有 subagent_id（sa_1 这种）、状态和回答。回答太长只给开头结尾并写明一共多少字；要看全文或者它中间的每一步，先 load_history_skill，再用 retrieve_tool_history 填 subagent=编号（再加 subagent_final=true 读它交回的完整回答）。
        子代理交回以后还开着：要追问或让它接着做，用 message_subagent（发完马上返回，做完同样用 [子代理汇报] 交回）；用完了用 close_subagents 关掉。5 分钟没用 App 会自动关掉；调用时报“已关闭”就是被关了，需要的话重新派。
        要停下还在干活的子代理（用户让停、方向错了、不需要了），用 stop_subagents；用户也可以自己在右上角停（单个或全部），用户停的会在之后的 [子代理汇报] 里写明。用户点停止按钮只停你这一轮回答，不停子代理。
        权限：子代理的工具和你用同样的权限设置，要用户同意的照样弹卡片。删掉整个文件夹、网页上提交或发送（删除、发帖、购买也算）、打开来路不明的链接、第一次用 SSH、SSH 上的每一条高危命令（删整个目录、格式化、关机重启这类）这些，不管权限怎么设，App 会先单独发一个请求给你审（只给你看任务说明、它的意图和要做的事），你回同意、不同意或问用户；拿不准再问用户，别动不动就问。局域网和互联网来回跳照旧直接问用户。
        用户可以打开子代理的页面看它干活、打断它、给它发话，也可以单独停掉某一个；结果里写“用户停了这个”的，不要再派同样的活，除非用户要。
        向用户说明时只讲结果和要点，不要大段复述子代理的原话。
        """

    /// 主对话系统提示里那一段（照浏览器的办法：只说怎么读，规则随读技能的结果给，系统提示不跟着变）。
    static let subagentMainPromptSection = """
        [子代理]

        活很大、能拆成几块互不依赖、可以同时做时（分头查资料、分别处理几份文件等），可以派子代理并行做：先调用 load_subagent_skill，purpose 填一句要做什么；App 会加上派活的工具，并在结果里给出使用规则。工具列表里已经有 delegate_tasks 就不用再读。小事自己做，不要派。
        """

    /// 子代理自己的系统提示里那一段（代替主对话的 [问用户]）。
    static let subagentRolePromptSection = """
        [子代理]

        你是主 AI 派出来的子代理，只负责第一条消息里的任务（任务说明是主 AI 写的）。照任务说明做，不做说明以外的事；做完把结果按说明要求的格式写在最后一条回复里，这条回复会原样交给主 AI。
        你看不到用户，也不能直接问用户。任务说明不清楚、或者要做的决定超出说明的范围，用 ask_main 问主 AI，主 AI 拿不准会去问用户；能自己判断的就别问。用户也可能打开你的页面直接给你发话，用户的话优先。
        你不能改长期记忆，不能再派子代理。文件夹和主对话是同一个，可能还有别的子代理在用：不要覆盖、删除不是你写的文件，除非任务说明让你这么做；临时文件放在自己的子文件夹里。
        有些操作（删掉整个文件夹、网页上提交或发送、打开来路不明的链接、第一次用 SSH、SSH 上的每一条高危命令）会先给主 AI 审，没通过工具结果会写原因：按原因换办法，或者在最后的回复里说明没做成。
        做事认真仔细，做完最好检查一遍。
        """
}
