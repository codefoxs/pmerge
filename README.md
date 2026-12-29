# pmerge

SQL-style merge for Stata, powered by DuckDB.

Perform non-equi joins, range matching, and cross-format merges directly in Stata using SQL syntax.

## Why pmerge?

Stata's native `merge` only supports equi-joins. Common research tasks like CRSP-Compustat linking require range matching (`a.datadate >= b.linkdt AND a.datadate <= b.linkenddt`), which forces awkward workarounds with `joinby` + `keep if`. **pmerge** brings SQL JOIN syntax into Stata, making these operations simple and fast.

+ **SQL JOIN syntax** — LEFT, RIGHT, INNER, FULL, CROSS and ASOF joins with arbitrary ON conditions
+ **Master stays in memory** — row order, storage types, labels, notes and extended missing values are untouched
+ **Fast on large files** — only the columns you use are read; only the ON/WHERE columns are sent to DuckDB
+ **Non-equi joins** — range matching, inequality conditions, date interval lookups
+ **Cross-format** — merge across .dta, .parquet, .sas7bdat, .sav, .csv files (highly recommend parquet!)
+ **Familiar output** — generates `_merge` indicator (1/2/3) just like native `merge`
+ **Automatic conflict resolution** — duplicate column names handled with `_1` suffix on using-side

## Requirements

+ Stata 16.0+
+ Python 3.8+ with `duckdb` (`pip install duckdb`)
+ [`pq`](https://github.com/jrothbaum/stata_parquet_io) command installed

## Install

```stata
* Latest version
cap ado uninstall pmerge
net install pmerge, from("https://raw.githubusercontent.com/codefoxs/pmerge/main/") replace

* Old versions
cap ado uninstall pmerge
net install pmerge, from("https://raw.githubusercontent.com/codefoxs/pmerge/v#.#.#/") replace
```

Make sure Python is configured in Stata:

```stata
set python_exec "D:/Python311/python.exe", permanently
```

Make sure `pq` is installed in Stata:

```stata
ssc install pq, replace
```

### Which `pq` version to use

**Use `pq` 4.0.2 for now, not 4.0.6** (the latest GitHub release as of December 2026). SSC had 4.0.2 at that time. `which pq` shows your version. If you have 4.0.6, install 4.0.2 from SSC with the command above or from its [release page](https://github.com/jrothbaum/stata_parquet_io/releases/tag/v4.0.2), then restart Stata.

`pq` 4.0.6 cannot read SAS and SPSS files of about 100 MB or more ([#59](https://github.com/jrothbaum/stata_parquet_io/issues/59), fix proposed in [#64](https://github.com/jrothbaum/stata_parquet_io/pull/64)). With such files, `pmerge` falls back to Stata's `import`: the merge still runs but is slower, and some SAS dates may come in as plain numbers without a date format.

These problems are in both versions and are also reported to the `pq` author. `pmerge` works around them, but they matter if you call `pq` directly:

| Problem in `pq` | Status |
|:--|:--|
| On Windows, `clear all` after using `pq` can crash or freeze Stata | [#60](https://github.com/jrothbaum/stata_parquet_io/issues/60), fix proposed in [#65](https://github.com/jrothbaum/stata_parquet_io/pull/65) |
| `pq use_sas` can return rows in a different order, even with `preserve_order` | [#61](https://github.com/jrothbaum/stata_parquet_io/issues/61), fix proposed in [#66](https://github.com/jrothbaum/stata_parquet_io/pull/66) |
| `DECIMAL`, list and struct columns in parquet files load as all missing | [#62](https://github.com/jrothbaum/stata_parquet_io/issues/62) (`pmerge` converts `DECIMAL` and stops with an error for list and struct columns) |
| SPSS value labels replace the numbers, SAS/SPSS variable labels are lost, and `%tm`, `%tq`, `%ty` variables are saved as daily dates | [#63](https://github.com/jrothbaum/stata_parquet_io/issues/63) |

## Syntax

```stata
pmerge "ON_condition" using filename , [options]

pmerge using filename , jointype(CROSS) [options]
```

| Option               | Description                                                  |
| -------------------- | ------------------------------------------------------------ |
| `keepusing(varlist)` | Using variables to keep; master kept unless an `a.` column is named. `*` = all, `a.*` = master all, `b.*` = using all. Wildcards (`c_*`, `x?`) and ranges (`x1-x5`) are allowed |
| `keepcase(spec)`     | Combine two key columns into one. Format: `a.col b.col alias \| ...` |
| `jointype(type)`     | LEFT / RIGHT / INNER / FULL / CROSS / ASOF / ASOF LEFT. Default: **LEFT** |
| `where(condition)`   | SQL WHERE filter applied after JOIN                          |
| `unique(side)`       | `using`: error if a master obs matches more than one using obs; `master`: the reverse; `both` |
| `nogenerate`         | Suppress `_merge` variable                                   |
| `generate(varname)`  | Custom name for merge indicator. Default: `_merge`           |
| `verbose`            | Display the SQL query                                        |

At least one of `keepusing()` and `keepcase()` is required. Temporary files live in Stata's temporary directory and are removed automatically, so several Stata sessions can run `pmerge` in the same folder.

## pmerge and SQL side by side

In both columns, `a` is the master (the data in memory) and `b` is the using file. Matching colors mark the same part of the query.

<!-- compare:start -->

**Left join.** Keep every master row and add `roa`.

<img src="docs/img/left.svg" width="100%" alt="Left join: pmerge code next to the equivalent SQL">

<details>
<summary>Copy the code</summary>

```stata
use firms, clear
pmerge "a.id=b.id AND a.year=b.year" ///
    using "roa.dta", ///
    keepusing(roa) join(LEFT) nogen
```

```sql
SELECT a.*, b.roa
FROM firms a
LEFT JOIN roa b
  ON a.id=b.id AND a.year=b.year
```

</details>

**Range join.** Find the link that was valid on each date.

<img src="docs/img/range.svg" width="100%" alt="Range join: pmerge code next to the equivalent SQL">

<details>
<summary>Copy the code</summary>

```stata
use events, clear
pmerge "a.id=b.id AND a.d BETWEEN b.d1 AND b.d2" ///
    using "links.dta", ///
    keepusing(permno) join(LEFT) nogen
```

```sql
SELECT a.*, b.permno
FROM events a
LEFT JOIN links b
  ON a.id=b.id AND a.d BETWEEN b.d1 AND b.d2
```

</details>

**Full join with combined keys.** Keys are filled from whichever side has them.

<img src="docs/img/full.svg" width="100%" alt="Full join with combined keys: pmerge code next to the equivalent SQL">

<details>
<summary>Copy the code</summary>

```stata
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" ///
    using "ww.dta", ///
    keepcase(a.id b.id id | a.year b.year year) ///
    keepusing(a.sa b.ww) join(FULL) nogen
```

```sql
SELECT COALESCE(a.id, b.id) AS id,
  COALESCE(a.year, b.year) AS year,
  a.sa, b.ww
FROM sa a
FULL JOIN ww b
  ON a.id=b.id AND a.year=b.year
```

</details>

**Inner join with a filter.** Matched rows from 2010 onwards.

<img src="docs/img/where.svg" width="100%" alt="Inner join with a filter: pmerge code next to the equivalent SQL">

<details>
<summary>Copy the code</summary>

```stata
use firms, clear
pmerge "a.id=b.id AND a.year=b.year" ///
    using "roa.dta", ///
    keepusing(roa) join(INNER) nogen ///
    where(a.year >= 2010)
```

```sql
SELECT a.*, b.roa
FROM firms a
INNER JOIN roa b
  ON a.id=b.id AND a.year=b.year
WHERE a.year >= 2010
```

</details>

**Nearest earlier match.** The latest rating on or before each date.

<img src="docs/img/asof.svg" width="100%" alt="Nearest earlier match: pmerge code next to the equivalent SQL">

<details>
<summary>Copy the code</summary>

```stata
use events, clear
pmerge "a.id=b.id AND a.d>=b.rdate" ///
    using "ratings.dta", ///
    keepusing(rating) join(ASOF LEFT) nogen
```

```sql
SELECT a.*, b.rating
FROM events a
ASOF LEFT JOIN ratings b
  ON a.id=b.id AND a.d>=b.rdate
```

</details>

**Cross join.** Every firm paired with every date.

<img src="docs/img/cross.svg" width="100%" alt="Cross join: pmerge code next to the equivalent SQL">

<details>
<summary>Copy the code</summary>

```stata
use ids, clear
pmerge using "dates.dta", ///
    keepusing(date) join(CROSS) nogen
```

```sql
SELECT a.*, b.date
FROM ids a
CROSS JOIN dates b
```

</details>

<!-- compare:end -->

| pmerge                       | SQL                                   |
| ---------------------------- | ------------------------------------- |
| data in memory               | `FROM master a`                       |
| `using "file"` + `join(LEFT)` | `LEFT JOIN file b`                   |
| `"a.id=b.id"`                | `ON a.id=b.id`                        |
| `keepusing(x1 x2)`           | `SELECT a.*, b.x1, b.x2`              |
| `keepusing(a.id b.x1)`       | `SELECT a.id, b.x1`                   |
| `keepcase(a.id b.id id)`     | `COALESCE(a.id, b.id) AS id`          |
| `where(a.year >= 2010)`      | `WHERE a.year >= 2010`                |

The SQL shown is the equivalent query. The query `pmerge` actually runs returns row numbers only (see [How it works](#how-it-works)); add `verbose` to display it.

## More examples

### CRSP-Compustat link table

```stata
use compustat, clear
pmerge "a.gvkey=b.gvkey AND a.datadate>=b.linkdt AND (a.datadate<=b.linkenddt OR b.linkenddt IS NULL)" ///
    using "ccm_link.parquet", ///
    keepusing(permno permco) nogen join(LEFT) unique(using)
```

`unique(using)` stops with an error, leaving the data unchanged, if the link table would duplicate a master row.

### Other file formats

```stata
use master, clear
pmerge "a.gvkey=b.gvkey AND a.fyear=b.fyear" using "compustat.sas7bdat", ///
    keepusing(at sale) nogen join(LEFT)
```

## How it works

1. The columns used in `ON` and `where()`, plus a row number, are saved to temporary Parquet files (master and using)
2. DuckDB joins them and returns pairs of row numbers, in master order
3. The master stays in memory; rows are dropped or duplicated only if the join requires it
4. The using columns are copied in by row number, together with their storage types, formats and labels

For a `.parquet` using file, DuckDB reads the needed columns directly from the file.

## Merge indicator

By default, `pmerge` generates a `_merge` variable. It works with every join type: `join(LEFT)` never yields 2, `join(FULL)` yields all three values.

```
    Result                      Number of obs
    -----------------------------------------
    Not matched (master only)           1,234
    Not matched (using only)              567
    Matched                            45,678
    -----------------------------------------
    Total                              47,479
```

| Value | Label       | Description                   |
| ----- | ----------- | ----------------------------- |
| 1     | master only | Observation from master only  |
| 2     | using only  | Observation from using only   |
| 3     | matched     | Observation matched from both |

Use `nogenerate` to suppress, or `generate(varname)` to customize the variable name. If the variable already exists, `pmerge` stops with an error, as `merge` does.

## Stored results

`r(N)`, `r(N_master)` (obs before the merge), `r(N_matched)`, `r(N_master_only)`, `r(N_using_only)`, `r(N_dup_master)` (master obs matched more than once), `r(N_dup_using)`, `r(jointype)`, `r(sql)`.

## Labels and formats

Master labels never change. For using variables:

| Using file  | Variable labels | Value labels | Date formats |
| ----------- | --------------- | ------------ | ------------ |
| `.dta`      | kept            | kept         | kept         |
| `.parquet`  | kept if saved with `pq save, statametadata` | same | same; otherwise `%tm`, `%tq`, ... show as `%td` |
| `.sav`      | kept            | kept         | kept         |
| `.sas7bdat` | kept            | stored outside the file by SAS | kept |
| `.csv`      | none in file    | none in file | none in file |

## Differences from native merge

+ A numeric missing key is NULL in SQL and never matches, not even another missing; `merge` matches `.` with `.`. Empty strings do match each other.
+ In SQL conditions `b.x > 5` is not true when `b.x` is missing.
+ Comparing a string with a number converts the string, so `"001"` and `"1"` both match 1. `pmerge` displays a warning; use `CAST()` to be explicit.
+ `%td` variables are SQL dates in conditions: `a.d>=b.d-30` and `year(a.d)` work; compare with a constant as `a.d >= DATE '2020-01-31'`. `%tm`, `%tq`, `%ty` and similar are plain Stata numbers.
+ In a `.csv` file, codes such as `001` may be read as numbers.

## What's new in 0.2.0

Changes since 0.1.4:

+ The default join is LEFT (was FULL), and generating `_merge` no longer forces FULL. **Write `join(FULL)` where you need using-only rows.**
+ `_merge` is now correct when a key, or the first variable in the ON condition, is missing.
+ `keepcase()` without `keepusing()` keeps the master variables, and malformed groups are errors.
+ `.sav` and `.sas7bdat` files are read by Stata's own `import`: labels are kept, labeled SPSS variables stay numeric (they became strings), and row order is stable.
+ On Windows, `clear all` could freeze Stata after `pq` had been used; `pmerge` now keeps the `pq` plugin loaded to avoid this.
+ A variable that is not found returns code 111 (was 198).
+ `pmerge, clear` is removed: nothing is written to the working directory any more. Delete that line from old do-files, and delete any `.pmerge_parquet/` folder left by an earlier version.

## keepusing keeps the master by default

As with Stata's `merge`, all master variables are kept when `keepusing()` names no `a.` column, so `keepusing(x1 x2)` and `keepusing(b.x1 b.x2)` both return the master data plus `x1` and `x2`. Naming any `a.` column switches to an explicit list:

```stata
pmerge "a.id=b.id" using "u.dta", keepusing(x1) nogen join(LEFT)        // master + x1
pmerge "a.id=b.id" using "u.dta", keepusing(a.id b.x1) nogen join(LEFT)  // id and x1 only
```

## Duplicate column names

When master and using share column names, master columns keep their original names and using-side duplicates are automatically renamed with a `_1` suffix. Columns combined by `keepcase` are not repeated. Names longer than 32 characters are shortened.

```
note: renamed b.gvkey -> gvkey_1, b.year -> year_1
```

## Variable names are case sensitive

Stata treats `lev` and `LEV` as two different variables, and `pmerge` follows Stata, not SQL. Names that differ only in case are **not** duplicates: both survive the merge under their own names, and neither gets a `_1` suffix.

This matters because DuckDB identifiers are case insensitive. Left to itself, DuckDB would rename `LEV` to `LEV_1` on read, and would silently resolve `a.LEV` to `a.lev` — returning the wrong column without any error. `pmerge` works around this by reading the real variable names out of the Parquet metadata and giving case-colliding columns unique internal handles for the duration of the query.

Column references are matched exactly first. A differently-cased spelling still resolves as long as it is unambiguous (`a.LEV` finds `lev` when `lev` is the only candidate), but if both `lev` and `LEV` exist, an inexact spelling is rejected rather than guessed at:

```
. pmerge "a.id=b.id" using "u.dta", keepusing(a.Lev)
pmerge: a.Lev is ambiguous: master data has lev and LEV -- spell it exactly
```

## Demo and tests

`demo/full_demo.do` creates its own data and runs every feature. Set the path at the top, then run it.

```stata
do "tests/test_pmerge.do" "path/to/pmerge"
```

## Author

1. 公众号：凯恩斯学计量
2. Claude Opus 5.6