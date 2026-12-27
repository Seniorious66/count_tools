# M7 偶活记录、多模型海报识图与参活 BI 规划规格（2026-12-27）

本规格面向个人版新里程碑 **`M7`（App 产品目标 `1.4.0`）**，基于用户 2026-12-27 提出的需求、3 张真实偶活宣发/TT 样例图（网格海报、含 Live+Meet 双时段花体海报、35 项跨午夜长表）及同日确认的 4 项设计决策与「识别后默认直接保存、不二次阻断确认」习惯编写。

> 当前状态：**仅完成规划与真实 Flutter 视图渲染预览**；未修改任何业务代码、数据库 schema、Android 清单或构建 APK。

---

## 1. 用户已确认的核心设计决策

1. **入口布局（`DEC-100`）**：底部导航栏由 4 Tab 扩为 **5 Tab**（`首页 / 偶活 / 记录 / 券库 / 统计`），`管理` 与 `设置` 维持顶部 AppBar 入口。
2. **多模型视觉 API 配置与免二次确认识别流（`DEC-101`）**：
   - App 内置「AI 视觉识别模型」管理页，支持保存**多个 API 配置 Profile**（名称、协议类型：OpenAI 兼容 / Gemini 原生、Base URL、API Key、模型名、当前默认开关与「测试连接」），便于用户对比不同视觉模型识别率后自行决定长期主力模型；
   - **识别后默认直接自动落库保存并跳转偶活详情页**，不额外插入二次确认阻断页；用户在详情页可仅点选修改自己关心的个别团或时间，也可一键「换模型重识」覆盖刷新当前场次时间表；
   - 网络请求仅在用户主动点击「识图导入 / 换模型重识 / 测试连接」时由 Dart `dart:io` `HttpClient` 直连用户配置端点，绝不后台静默联网或上传账本数据库；API Key 仅存本机，**不写入 CSV、日志与普通备份导出**。
3. **团体模糊匹配与自动入库（`DEC-102`）**：
   - 识别出的演出团体按大小写/空白/标点归一化与中英子串模糊匹配现有 `catalog_groups`（如 `YUMEUTSUTSU` ↔ `yemeutsutsu`、`碎夜瑠璃LapisLazuli` ↔ `碎夜瑠璃`）；
   - 未匹配到的有效演出团在保存场次的同事务内**自动写入 `catalog_groups`**（并记录来源标记 `origin = 'event_parse'` 与 `source_event_id`），`入场+换气`、`跨年SP环节` 等过场条目标记为 `interlude` 不建团；
   - 若用户对该场次执行「换模型重识」或「删除场次」，自动检测并清理仅由该场次创建且尚无任何成员、券种、记录或其他偶活引用的孤立自动团，兼顾免确认体验与团体库整洁。
4. **偶活统计 BI 与总追星支出联动（`DEC-100`）**：
   - 统计页在 `今日 / 周 / 月 / 年 / 所有` 同源时间范围下新增「偶活」视图：统计感兴趣 / 已购票 / 已入场场次、入场率、门票总花费与均价、常看团体频次排行（按已入场场次）与常去场地排行；
   - 新增「总追星支出」汇总卡，支持查看 `Cheki + 赠券 + 门票` 总支出及分项占比，同时保持原有 `成员 / 成员花费 / 团体花费` 口径不被静默改写。
5. **记切（Cheki）与偶活场次联动**：
   - 记切页「发生时间与偶活场次」优先列出**当天及前一天**的偶活场次供一键选择（覆盖跨午夜活如 12.31→04:00 与次日补录），点选自动带入该场次日期并记录可选 `event_id`；
   - 完整保留手动选日/改日、清除关联与不关联场次的能力；旧记录 `event_id` 为 `null` 保持不变；偶活详情页支持反查本场关联 Cheki 数量、Cheki 花费与含门票总支出。

---

## 2. 存储、迁移与兼容设计（SQLite `schema 9 → 10`）

- **纯加法升级 `schema 9 → 10`**（不改写任何历史记录、金额、库存、审计或旧四表事实）：
  - `cheki_events`：`id`、`title`、`occurred_on`（可空 ISO 日期，跨午夜活以开演日为准）、`venue`、`open_time`、`start_time`、`crosses_midnight`、`poster_path`（存于 `app_flutter/event_posters/<id>.jpg`，自动随 `BackupStore` 与 PhoneBackup 桥接完整备份）、`interested`（默认 1）、`ticket_purchased`（0/1）、`ticket_price_raw`（可空精确文本，沿用 `DEC-045/049` 可空与原文保留原则）、`attended`（0/1）、`parse_model_label`、`note`、`voided_json`、`created_at`、`updated_at`、`ext_json`。
  - `cheki_event_slots`：`id`、`event_id`、`sort_order`、`kind`（`group` / `interlude`）、`raw_name`、`group_id`（可空，关联 `catalog_groups.id`）、`match_kind`（`matched` / `auto_created` / `manual` / `none`）、`live_start`、`live_end`、`meet_start`、`meet_end`、`is_next_day`（0/1，支持 `00:15–04:00` 跨午夜）、`starred`（0/1，标记关注的团）。
  - `cheki_event_revisions`：留存偶活增删改与换模型重识的不可变审计修订。
  - `RecordInformation`（JSON 契约加法扩展）：新增可选 `event_id` 字段（与 `cheki_records` 兼容读取，旧记录缺键视为未关联）。
- **配套兼容必改清单（防遗漏）**：
  - `lib/data/database/schema.dart`：`StorageSchema.version = 10` + 校验器扩展；
  - `android/app/src/main/kotlin/com/seniorious66/counttools/PhoneBackupBridgeCore.kt`：**同步将 `MAX_SCHEMA_VERSION` 由 `9` 升至 `10`**，确保 PhoneBackup 换机回灌可正常放行 `schema 10` 数据库；
  - `lib/cheki/data/backup_store.dart`、`scripts/verify-database.py`、`scripts/test-recovery.py`：同步验证 `schema 1–10` 逐级迁移、海报附件文件完整性携带及 API Key 脱敏/排除。

---

## 3. 分包排期（`M7` / App 目标 `1.4.0`，共 3 包 `10–16` 人日）

按高耦合基础优先拆为 3 个可独立验证的工作包（硬依赖链 `v1.6.0-r1 → v1.7.0 → v1.7.1 → v1.7.2`）：

| 工作包 | 名称 | 估算人日 | 拟候选 code 下界 | 核心交付范围 |
| :--- | :--- | :---: | :---: | :--- |
| **`v1.7.0`** | 偶活数据底座、备份兼容与手动管理 | `4–6` | `17000`（拟 `1.4.0-rc.1`） | `schema 9→10` 加法迁移与 `PhoneBackupBridgeCore` `MAX_SCHEMA_VERSION=10` 同步；`BackupStore`/Python 恢复与海报目录兼容；底部 5 Tab（新增「偶活」）；偶活列表/筛选/详情（含 Live+Meet 双时段、跨午夜标记、星标关注、买票/票价/入场一键切、手动增删改时间与条目）；团体模糊匹配与同事务自动建团/删场孤立团清理。 |
| **`v1.7.1`** | 海报选图与多模型视觉 LLM 识别 | `3–5` | `17001`（拟 `1.4.0-rc.2`） | `MainActivity.kt` 原生选图与 JPEG 压缩（零新增第三方插件）；`AndroidManifest.xml` 显式申请 `INTERNET` 权限；设置内「AI 视觉识别模型」多 Profile 管理（OpenAI 兼容 + Gemini、自定义 URL/Key/模型、测试连接、Key 仅存本机不入备份与 CSV）；基于 `dart:io` `HttpClient` 的视觉结构化解析（覆盖网格图/花体双时段/跨夜长表/缺年推断/过场识别），识别后直接自动保存直达详情页并支持「换模型重识」。 |
| **`v1.7.2`** | 记切关联偶活与偶活统计 BI | `3–5` | `17002`（拟 `1.4.0-rc.3`） | 记切页优先展示当天与前一天偶活快捷关联（自动带入日期与 `event_id`），保留手动改日与不关联；偶活详情反查本场关联 Cheki 与含门票总支出；统计页新增同周期「偶活」BI 视图（场次/购票/入场率/门票总计与均价/常看团体/常去场地）及「总追星支出（Cheki + 赠券 + 门票）」汇总卡；管理页同步偶活 CSV 导出。 |

---

## 4. 关键风险与缓解

- **`RISK-051`（引入联网能力与 API Key 泄露风险）**：应用首次在 release 引入 `INTERNET` 权限与第三方 API Key。缓解：仅由用户主动操作触发 HTTPS 请求；Key 仅存本机受控配置，导出 CSV、完整备份与日志全部排除/脱敏；解析失败时仅提示错误并保留原海报与既有数据，不破坏库。
- **`RISK-052`（自动建团导致团体库膨胀及换模型重识残余风险）**：单张音乐节海报可能含 30+ 团，直接自动保存若模型误识或更换模型重识易产生脏团体。缓解：Prompt 严格区分 `group` 与 `interlude`（过场不建团）；自动新建团体带 `origin=event_parse` 与 `source_event_id`，重识或删场时自动清理无其他引用的孤立自动团；同步评估团体筛选/选择框的搜索与最近常用排序体验。
