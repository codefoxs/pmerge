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

## Syntax

```stata
pmerge "ON_condition" using filename , [options]

pmerge , clear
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

At least one of `keepusing()` and `keepcase()` is required. `pmerge, clear` is only needed to remove a `.pmerge_parquet/` folder left behind by an earlier version; temporary files now live in Stata's temporary directory and are removed automatically, so several Stata sessions can run `pmerge` in the same folder.

## Examples

### Basic equi-join

```stata
use master, clear
pmerge "a.id=b.id" using "supplement.dta", keepusing(x1 x2)
```

### Range matching (CRSP-Compustat Link Table)

```stata
use compustat, clear
pmerge "a.gvkey=b.gvkey AND a.datadate>=b.linkdt AND (a.datadate<=b.linkenddt OR b.linkenddt IS NULL)" ///
    using "ccm_link.parquet", ///
    keepusing(permno permco) nogen join(LEFT) unique(using)
```

`unique(using)` stops with an error, leaving the data unchanged, if the link table would duplicate a master row.

### CROSS JOIN

```stata
pmerge using "dates.dta", keepusing(date) nogen join(CROSS)
```

### FULL JOIN with keepcase

When using FULL JOIN, key columns may be null on one side. `keepcase` resolves this by keeping the non-null value:

```stata
use master, clear
pmerge "a.stkcd=b.stkcd AND a.year=b.year" using "WW.dta", ///
    keepusing(a.sa b.ww) join(FULL) ///
    keepcase(a.stkcd b.stkcd stkcd | a.year b.year year)
```

### WHERE filter

```stata
use master, clear
pmerge "a.stkcd=b.stkcd AND a.year=b.year" using "SA.parquet", ///
    keepusing(sa) nogen join(LEFT) ///
    where(a.year >= 2010)
```

### Cross-format merge (SAS file)

```stata
use master, clear
pmerge "a.gvkey=b.gvkey AND a.fyear=b.fyear" using "compustat.sas7bdat", ///
    keepusing(at sale) nogen join(LEFT)
```

### Clean up temporary files

```stata
pmerge, clear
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

## Differences from native merge

+ A numeric missing key is NULL in SQL and never matches, not even another missing; `merge` matches `.` with `.`. Empty strings do match each other.
+ In SQL conditions `b.x > 5` is not true when `b.x` is missing.
+ Comparing a string with a number converts the string, so `"001"` and `"1"` both match 1. `pmerge` displays a warning; use `CAST()` to be explicit.
+ In a `.csv` file, codes such as `001` may be read as numbers.

## Changes since 0.1.4

+ The default join is LEFT (was FULL), and generating `_merge` no longer forces FULL. **Write `join(FULL)` where you need using-only rows.**
+ `_merge` is now correct when a key, or the first variable in the ON condition, is missing.
+ `keepcase()` without `keepusing()` keeps the master variables, and malformed groups are errors.
+ A variable that is not found returns code 111 (was 198).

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

## Tests

```stata
do "tests/test_pmerge.do" "path/to/pmerge"
```

## Author

1. 公众号：凯恩斯学计量
2. Claude Opus 4.6