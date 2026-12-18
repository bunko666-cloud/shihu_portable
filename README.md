<p align="center">
  <img src="assets/shihu-logo.png" alt="shihu (石虎) logo" width="200" />
</p>

[![PostgreSQL 14-19 tests](https://github.com/bunko666-cloud/shihu_portable/actions/workflows/test.yml/badge.svg)](https://github.com/bunko666-cloud/shihu_portable/actions/workflows/test.yml)

# shihu_portable 0.1.0 — 石虎（shihu）的純 SQL / PL/pgSQL 可攜版

> **English summary.** `shihu_portable` is a pure SQL / PL/pgSQL re-implementation of the
> [shihu](https://github.com/bunko666-cloud/shihu) array-statistics extension (Rust/pgrx). It targets managed
> PostgreSQL services such as Amazon RDS and GCP Cloud SQL, where user-compiled Rust extensions cannot be
> installed and PL/Python / PL/R are not offered. All 91 public objects (90 functions + the aggregate
> `shihu_concat_agg`) keep exactly the same names, argument types, return types, volatility, strictness and
> PARALLEL labels as the Rust version. It can be installed three ways: a plain `.sql` script that creates a
> `shihu_portable` schema, `CREATE EXTENSION` from the filesystem, or `pg_tle`. Verified on PostgreSQL 19.0
> (Rocky Linux 10.3 aarch64, ARM64): a 1,532-case Python reference oracle matches the portable edition in
> 1532/1532 cases in all three install modes. Functional verification only — no performance testing was done.
> License: PostgreSQL License. Supported PostgreSQL versions: 14–19 (tested).

shihu（Rust/pgrx 擴充，[github.com/bunko666-cloud/shihu](https://github.com/bunko666-cloud/shihu)，commit `9246228`）提供陣列統計函式 `shihu_*`。
在 Amazon RDS、GCP Cloud SQL 等託管服務上無法安裝自行編譯的 Rust 擴充，而且這些服務也沒有提供 PL/Python、PL/R。
`shihu_portable` 只用 LANGUAGE sql 與 plpgsql 重新實作同一組 API，函式名稱、參數型別、回傳型別、
IMMUTABLE / STRICT / PARALLEL SAFE 都與 Rust 版相同，因此可以直接在託管服務上用 psql 安裝。

## 內容

| 檔案 | 用途 |
|---|---|
| `shihu_portable--0.1.0.sql` | 擴充腳本（使用 `@extschema@`），搭配 control 檔放到伺服器的 extension 目錄 |
| `shihu_portable.control` | `relocatable = false`（原因見下） |
| `install_plain.sql` | 不需要伺服器檔案系統權限：建立 schema `shihu_portable` 並在其中建立函式（不註冊為 extension） |
| `pgtle_install_shihu_portable.sql` | 以 `pgtle.install_extension('shihu_portable','0.1.0',...)` 註冊，之後 `CREATE EXTENSION shihu_portable` |
| `uninstall_plain.sql` | `DROP SCHEMA shihu_portable CASCADE` |
| `uninstall_extension.sql` | `DROP EXTENSION shihu_portable`，並附上 pg_tle 的 `pgtle.uninstall_extension` |
| `tests/` | Python 參考實作、Base R 參考、彙整報表與語意探針 SQL |
| `results/` | 三種安裝方式的逐函式比較表，以及 pg_tle 版本支援表 |

## 三種安裝方式

所有 psql 都建議加 `-X`。

1. **一般 SQL 腳本**（只要有在資料庫建立 schema 的權限即可，最適合沒有 pg_tle 的託管服務）：
   ```bash
   psql -X -d DB -f install_plain.sql
   ```
   之後用 `shihu_portable.shihu_median(...)` 或 `SET search_path = shihu_portable, public;`。
   解除安裝：`psql -X -d DB -f uninstall_plain.sql`。
2. **檔案系統 `CREATE EXTENSION`**（自行管理的伺服器）：把 control 與 SQL 複製到 `pg_config --sharedir`/extension/，
   ```sql
   CREATE SCHEMA shihu_portable;
   CREATE EXTENSION shihu_portable SCHEMA shihu_portable;
   ```
3. **pg_tle**（Amazon RDS 等有提供 pg_tle 的服務）：需要 `shared_preload_libraries` 含 pg_tle，並具有 `pgtle_admin` 角色。
   ```bash
   psql -X -d DB -f pgtle_install_shihu_portable.sql
   ```
   再執行 `CREATE EXTENSION shihu_portable;`。

注意：pg_tle 註冊的擴充名稱不能和 extension 目錄中已存在的 `.control` 同名，否則
`pgtle.install_extension` 會回報 `control file already exists for the "shihu_portable" extension`。
也就是說，同一台伺服器不能同時安裝「檔案系統版」和「pg_tle 版」的 `shihu_portable`。

### 為什麼 relocatable = false
PostgreSQL 只在 **非 relocatable** 的擴充中把 `@extschema@` 換成目標 schema；relocatable 擴充不會替換
（原始碼註解：「For a relocatable extension, we needn't do this」）。本腳本以 `@extschema@.` 限定內部輔助函式，
所以必須 `relocatable = false`。安裝時可用 `SCHEMA` 指定 schema；若該 schema 不存在要先建立。
pg_tle 一律把擴充寫成 `relocatable = false`，所以 pg_tle 路徑也會正確替換。

## 相容性

| 項目 | 結果 |
|---|---|
| 公開物件數 | 91（90 個函式 + 聚合 `shihu_concat_agg`），與 Rust 版 91 個一致 |
| 簽章、回傳型別 | 逐一比對一致，無預設參數 |
| IMMUTABLE / STRICT / PARALLEL | 一致：90 個函式皆 IMMUTABLE、STRICT、PARALLEL SAFE；聚合 IMMUTABLE、非 STRICT、PARALLEL UNSAFE |
| 實作語言 | 81 個 LANGUAGE sql、9 個 plpgsql；聚合以 SQL 的 SFUNC 定義 |
| 內部輔助函式 | 32 個，名稱以 `shihu_portable_` 開頭 |
| PostgreSQL | 支援 14–19（已測試）：14.25、15.20、16.16、17.12、18.7、19.0，三種安裝方式（plain、檔案系統 CREATE EXTENSION、pg_tle 1.5.3）的 Python 參考對照全部通過；GitHub Actions 對 PG 14–19 持續測試。 / Supported PostgreSQL versions: 14–19 (tested) |
| pg_tle | 1.5.3（官方支援 PG 12–19），在 PG 19.0 正式版編譯、安裝、註冊成功 |

LANGUAGE plpgsql 的 9 個是：`shihu_sum(numeric[])`、`shihu_mean(numeric[])`、`shihu_mode(numeric[])`、`shihu_range(numeric[])`
與 5 個 `shihu_weighted_mean` 多載。原因是需要以 PERFORM 執行檢查（NaN/Infinity、長度、權重），
SQL 函式中的 CASE 或未被引用的子查詢仍可能計算到錯誤分支。

### pg_tle 版本支援

| PG 主版本 | 實測版本 | pg_tle | 編譯 | 安裝 | 經 pg_tle 安裝 shihu_portable | oracle |
|---|---|---|---|---|---|---|
| 19 | 19.0 | 1.5.3 | 成功 | 成功 | 成功 | Python vs portable 1532/1532 |

pg_tle 1.5.3 的 release notes 與 CI 矩陣涵蓋 PG 12 到 19，最高支援主版本為 19，並已在 19.0 正式版實測，因此不需要退回 PG 18。

## 函式清單

- 基礎：`shihu_count`、`shihu_null_count`、`shihu_min`、`shihu_max`（各 4 種型別）；`shihu_sum`、`shihu_mean`、`shihu_range`
- 分位數與離散：`shihu_median`、`shihu_iqr`、`shihu_mad`、`shihu_percentile`、`shihu_percentiles`、`shihu_trimmed_mean`
- 變異：`shihu_var_samp`、`shihu_var_pop`、`shihu_stddev_samp`、`shihu_stddev_pop`
- 分布：`shihu_histogram`（含指定上下界版本）、`shihu_summary`、`shihu_mode`（另支援 `text[]`）
- 加權與聚合：`shihu_weighted_mean`（5 個多載）、`shihu_concat_agg`

## 與 Rust 版的差異（已知）

1. **極小 numeric（約 1e-20）轉 float8 的 1 ulp 差異**：Rust 版使用自訂快速轉換，PostgreSQL 的 numeric→float8 轉型在
   1e-20、2e-20、3e-20 這類值上可能差 1 ulp。影響 n_tiny 資料的 mad、percentile、percentiles、var_samp、var_pop、
   stddev_samp、histogram、summary，相對差異約 1e-16（遠小於 1e-12）。但 `shihu_histogram(numeric)` 在 n_tiny、bins=4 時，
   邊界落點不同會讓 bin 計數不同（Rust：bin2=0、bin3=1；portable 與 Python/R 參考：bin2=1、bin3=0）。這是唯一的計數差異。
2. PL/pgSQL 發生錯誤時，錯誤訊息會多出 `CONTEXT: PL/pgSQL function ...` 行；錯誤訊息本身與 SQLSTATE 相同。
3. 效能：未做任何效能測試，也不宣稱速度。

除此之外，1532 個案例中 Rust 與 portable 的輸出（去掉 CONTEXT 行後）完全相同，或只差上述 1 ulp。

## 驗證

- 測試環境：Rocky Linux 10.3 aarch64（ARM64）測試 VM，PostgreSQL 19.0。
- `tests/oracle_shihu.py`：純 Python 參考實作，對照 Rust shihu 與 portable，共 1532 個案例，
  涵蓋 NULL、空陣列、單一元素、陣列內 NULL、NaN/±Infinity、奇偶長度、眾數平手、帶正負號的零、多維陣列、非 1 下界等。
- `tests/r_oracle_shihu.R`：Base R 4.6.2 參考（quantile type 7、median、IQR、sd、var…）。
- `tests/compare_report.py`：彙整成每個函式的比較表。
- 每個 SQL 測試都先設定 `SET statement_timeout` 與 `SET temp_file_limit`。

結果（三種安裝方式：plain schema、pg_tle、檔案系統 CREATE EXTENSION，逐函式比較表完全相同）：

| 比較 | 通過 / 案例 |
|---|---|
| Python 參考 vs portable | 1532 / 1532 |
| Python 參考 vs Rust | 1531 / 1532（唯一差異：histogram numeric n_tiny bins=4） |
| Base R vs portable | 1506 / 1528 |
| Base R vs Rust | 1505 / 1528 |

Rust vs portable：1385 個完全相同、136 個只差 PL/pgSQL CONTEXT 行、10 個在 1e-12 相對誤差內、1 個實際差異（上述 histogram）。
Base R 的差異都來自 R 本身的行為：±Inf 參與計算時 shihu 依設計產生 NaN 而 R 給 ±Inf；R 不區分 -0 與 0；
R 的整數以 double 表示，bigint 極值（±9223372036854775807）會失去精度。`shihu_concat_agg` 的 4 個案例未在 R 中重算。

## 相關連結

- 原版 Rust 擴充：[github.com/bunko666-cloud/shihu](https://github.com/bunko666-cloud/shihu)
- 石虎部落格系列：
  - [石虎 × PG 19（一）：告別 `LATERAL unnest()` 爆炸](https://bunko666-cloud.github.io/posts/shihu01-pg19-zero-unnest-array-stats/)
  - [石虎 × PG 19（六）：雙引擎差分驗證與完整基準報告](https://bunko666-cloud.github.io/posts/shihu06-pg19-dual-oracle-benchmark-guide/)
  - [石虎 × PG 19（番外）：3 列資料、5 分鐘看懂石虎](https://bunko666-cloud.github.io/posts/shihu07-pg19-five-minute-mini-example/)
- 可攜版文章：[石虎可攜版 shihu_portable](https://bunko666-cloud.github.io/posts/shihu-portable-pg19-plpgsql-pg-tle/)

## 作者

見 [CONTRIBUTORS.md](CONTRIBUTORS.md)。授權：PostgreSQL License（見 [LICENSE](LICENSE)）。
