{smcl}
{* *! version 0.2.0 30Dec2026}{...}
{vieweralsosee "[R] merge" "help merge"}{...}
{vieweralsosee "[R] joinby" "help joinby"}{...}
{vieweralsosee "[R] pq" "help pq"}{...}
{vieweralsosee "" "--"}{...}
{viewerjumpto "Syntax" "pmerge##syntax"}{...}
{viewerjumpto "Description" "pmerge##description"}{...}
{viewerjumpto "Options" "pmerge##options"}{...}
{viewerjumpto "Supported formats" "pmerge##formats"}{...}
{viewerjumpto "Differences from merge" "pmerge##differences"}{...}
{viewerjumpto "Stored results" "pmerge##results"}{...}
{viewerjumpto "Examples" "pmerge##examples"}{...}
{viewerjumpto "Requirements" "pmerge##requirements"}{...}
{viewerjumpto "Author" "pmerge##author"}{...}
{title:Title}

{p2colset 5 15 15 2}{...}
{p2col :{hi:pmerge} {hline 2}}SQL-style merge powered by DuckDB (requires {help pq} and Python){p_end}
{p2colreset}{...}

{marker syntax}{...}
{title:Syntax}

{p 8 14 4}{cmd:pmerge} {it:"ON_condition"} {cmd:using} {it:filename} , [{it:options}]

{p 8 14 4}{cmd:pmerge} {cmd:using} {it:filename} , {cmd:jointype(CROSS)} [{it:options}]

{synoptset 45 tabbed}{...}
{synopthdr}
{synoptline}
{syntab: Main (at least one required)}
{synopt: {opt keepu:sing(varlist)}}Variables to keep from the using file; all master variables are kept unless an {bf:a.} column is named. Use {bf:*} for all variables, {bf:a.*} for all master variables, {bf:b.*} for all using variables, or specify individual variables like {bf:b.var1 b.var2}. Variables without a prefix are assumed from the using table (b.). Wildcards ({bf:c_*}, {bf:x?}) and ranges ({bf:x1-x5}) are allowed{p_end}

{synopt: {opt keepc:ase(case_spec)}}Generate CASE WHEN columns for key variables. Format: {bf:a.col b.col alias}, separated by {bf:|} for multiple columns. Keeps the non-null value from either table, useful for FULL JOIN key columns{p_end}

{syntab: Join}
{synopt: {opt join:type(type)}}Type of SQL JOIN: {bf:LEFT}, {bf:RIGHT}, {bf:INNER}, {bf:FULL}, {bf:CROSS}, {bf:ASOF} or {bf:ASOF LEFT}. Default is {bf:LEFT}{p_end}

{synopt: {opt uniq:ue(side)}}Exit with an error if observations would be duplicated; {it:side} is {bf:using}, {bf:master} or {bf:both}{p_end}

{syntab: Filter}
{synopt: {opt where(condition)}}SQL WHERE clause applied after the JOIN. Uses SQL syntax with {bf:a.} and {bf:b.} prefixes{p_end}

{syntab: Merge indicator}
{synopt: {opt nogen:erate}}Do not generate the merge indicator variable{p_end}
{synopt: {opt gen:erate(varname)}}Name of the merge indicator variable. Default is {bf:_merge}. Values: 1 = master only, 2 = using only, 3 = matched.{p_end}

{syntab: Other}
{synopt: {opt verb:ose}}Display the SQL query{p_end}
{synoptline}
{p2colreset}{...}

{marker description}{...}
{title:Description}

{pstd}{cmd:pmerge} performs SQL-style JOIN operations on the current dataset (master) and an external file (using), powered by DuckDB via Python. Unlike Stata's native {cmd:merge}, it supports:{p_end}

{pstd}1. Non-equi joins (inequality conditions, range matching, e.g., {it:a.date >= b.linkdt AND a.date <= b.linkenddt}){p_end}
{pstd}2. Multiple file formats as input (.dta, .parquet, .sas7bdat, .sav, .csv){p_end}
{pstd}3. SQL WHERE filtering applied during the merge{p_end}
{pstd}4. CASE WHEN logic for resolving key columns in FULL JOINs{p_end}

{pstd}The ON condition uses SQL syntax with {bf:a.} referring to the master dataset and {bf:b.} referring to the using file. Multiple conditions are connected with {bf:AND}.{p_end}

{pstd}When two tables share column names, master columns keep their original names and using-side duplicates are automatically renamed with a {bf:_1} suffix.{p_end}

{pstd}Only the columns used in the ON and WHERE conditions are sent to DuckDB, which returns matching row numbers. The master dataset stays in memory: its row order, storage types, labels, notes and extended missing values do not change. Using-only observations are placed at the end. Temporary files are kept in Stata's temporary directory and removed automatically.{p_end}

{pstd}Variable names are case sensitive, as in Stata: {bf:lev} and {bf:LEV} are two different variables, both are kept, and neither is treated as a duplicate of the other. Column references are matched exactly first; a differently-cased spelling still resolves when it is unambiguous, but is rejected with an error when both spellings exist.{p_end}

{marker options}{...}
{title:Options}

{dlgtab:Main}

{phang}{opt keepusing(varlist)} specifies which variables to retain in the merged result. At least one of {opt keepusing()} or {opt keepcase()} must be specified.{p_end}

{pmore}As with {help merge}, every master variable is kept when {opt keepusing()} names no {bf:a.} column: {bf:keepusing(x1 x2)} and {bf:keepusing(b.x1 b.x2)} both return the master data plus {bf:x1} and {bf:x2}. Naming any {bf:a.} column, or {bf:a.*}, switches to an explicit column list, so {bf:keepusing(a.id b.x1)} returns {bf:id} and {bf:x1} only.{p_end}

{pmore}Use {bf:*} to keep all variables from both tables. Use {bf:a.*} or {bf:b.*} to keep all variables from master or using respectively. Specify individual variables with or without table prefix: {bf:b.ww} or simply {bf:ww} (defaults to using table; a name found only in the master is taken from the master).{p_end}

{phang}{opt keepcase(case_spec)} combines two columns into one: the first column where it is not missing, otherwise the second. If {opt keepusing()} is not specified, all master variables are kept. Each group has the format {bf:a.col b.col alias} (or {bf:a.col b.col} where alias defaults to the master column name). Multiple groups are separated by {bf:|}.{p_end}

{pmore}This is useful in FULL JOINs where key columns may be null on one side.{p_end}

{dlgtab:Join}

{phang}{opt jointype(type)} specifies the SQL JOIN type. Options are {bf:LEFT} (keep all master rows), {bf:RIGHT} (keep all using rows), {bf:INNER} (keep only matched rows), {bf:FULL} (keep all rows from both), {bf:CROSS} (cartesian product, no ON condition), or {bf:ASOF} and {bf:ASOF LEFT} (nearest match on one inequality). The default is {bf:LEFT}, whether or not a merge indicator is generated.{p_end}

{phang}{opt unique(side)} checks the join result before the data are changed. {bf:unique(using)} exits with code 459 if any master observation matches more than one using observation, as with {bf:m:1}; {bf:unique(master)} is the reverse; {bf:both} is as with {bf:1:1}. Without this option, a note reports how many master observations were duplicated.{p_end}

{dlgtab:Filter}

{phang}{opt where(condition)} applies a SQL WHERE clause after the JOIN. Use {bf:a.} and {bf:b.} prefixes to reference columns. Example: {bf:where(a.year >= 2010 AND b.ww IS NOT NULL)}.{p_end}

{dlgtab:Merge indicator}

{phang}{opt nogenerate} suppresses creation of the merge indicator variable.{p_end}

{phang}{opt generate(varname)} specifies the name of the merge indicator variable. Default is {bf:_merge}. The variable takes values 1 (master only), 2 (using only), or 3 (matched), with value labels attached automatically, and is available with every join type. It is an error if the variable already exists.{p_end}

{marker formats}{...}
{title:Supported file formats}

{pstd}The {cmd:using} file can be any of the following formats:{p_end}

{pstd}{bf:.parquet} {hline 2} Apache Parquet (used directly by DuckDB, fastest). Labels and formats are kept if the file was saved with {cmd:pq save, statametadata}{p_end}
{pstd}{bf:.dta} {hline 2} Stata dataset; only the needed variables are read. Also used for files with no or another extension, such as a {help tempfile}{p_end}
{pstd}{bf:.sas7bdat} {hline 2} SAS dataset (read via {helpb import sas}; variable labels are kept){p_end}
{pstd}{bf:.sav} {hline 2} SPSS dataset (read via {helpb import spss}; variable and value labels are kept){p_end}
{pstd}{bf:.csv} {hline 2} Comma-separated values (read via {cmd:pq use_csv}){p_end}

{marker differences}{...}
{title:Differences from merge}

{pstd}1. A numeric missing key is NULL in SQL and never matches, not even another missing value. Empty strings do match each other.{p_end}
{pstd}2. A comparison such as {bf:b.x > 5} is not true when {bf:b.x} is missing.{p_end}
{pstd}3. Comparing a string with a number converts the string, so "001" and "1" both match 1. A warning is displayed.{p_end}
{pstd}4. {bf:%td} variables are SQL dates in conditions: {bf:a.d>=b.d-30} and {bf:year(a.d)} work; compare with a constant as {bf:a.d >= DATE '2020-01-31'}. {bf:%tm}, {bf:%tq}, {bf:%ty} and similar are plain Stata numbers.{p_end}

{marker results}{...}
{title:Stored results}

{synoptset 22 tabbed}{...}
{p2col 5 22 26 2: Scalars}{p_end}
{synopt:{cmd:r(N)}}observations after the merge{p_end}
{synopt:{cmd:r(N_master)}}master observations before the merge{p_end}
{synopt:{cmd:r(N_matched)}}matched observations{p_end}
{synopt:{cmd:r(N_master_only)}}observations from master only{p_end}
{synopt:{cmd:r(N_using_only)}}observations from using only{p_end}
{synopt:{cmd:r(N_dup_master)}}master observations that matched more than one using observation{p_end}
{synopt:{cmd:r(N_dup_using)}}using observations that matched more than one master observation{p_end}
{p2col 5 22 26 2: Macros}{p_end}
{synopt:{cmd:r(jointype)}}join type used{p_end}
{synopt:{cmd:r(sql)}}SQL query{p_end}
{p2colreset}{...}

{marker examples}{...}
{title:Examples}
{hline}

{pstd}{bf:Basic merge (equi-join)}{p_end}
{phang2}{cmd:. sysuse auto, clear}{p_end}
{phang2}{cmd:. pmerge "a.make=b.make" using "prices.dta", keepusing(price_new)}{p_end}

{pstd}{bf:Range matching (CRSP-Compustat link table)}{p_end}
{phang2}{cmd:. use compustat, clear}{p_end}
{phang2}{cmd:. pmerge "a.gvkey=b.gvkey AND a.datadate>=b.linkdt AND (a.datadate<=b.linkenddt OR b.linkenddt IS NULL)" using "ccm_link.parquet", keepusing(permno permco) nogen join(LEFT) unique(using)}{p_end}

{pstd}{bf:FULL JOIN with keepcase for key columns}{p_end}
{phang2}{cmd:. use master, clear}{p_end}
{phang2}{cmd:. pmerge "a.stkcd=b.stkcd AND a.year=b.year" using "WW.dta", keepusing(a.sa b.ww) join(FULL) keepcase(a.stkcd b.stkcd stkcd | a.year b.year year)}{p_end}

{pstd}{bf:With WHERE filter}{p_end}
{phang2}{cmd:. use master, clear}{p_end}
{phang2}{cmd:. pmerge "a.stkcd=b.stkcd AND a.year=b.year" using "SA.parquet", keepusing(sa) nogen join(LEFT) where(a.year >= 2010)}{p_end}

{pstd}{bf:Keep all variables from both tables}{p_end}
{phang2}{cmd:. use master, clear}{p_end}
{phang2}{cmd:. pmerge "a.gvkey=b.gvkey AND a.fyear=b.fyear" using "annual.parquet", keepusing(*) nogen join(INNER)}{p_end}

{pstd}{bf:Custom merge indicator name}{p_end}
{phang2}{cmd:. use master, clear}{p_end}
{phang2}{cmd:. pmerge "a.id=b.id" using "supplement.dta", keepusing(x1 x2) gen(merge_supp)}{p_end}

{pstd}{bf:Cross-format merge (SAS file)}{p_end}
{phang2}{cmd:. use master, clear}{p_end}
{phang2}{cmd:. pmerge "a.gvkey=b.gvkey AND a.fyear=b.fyear" using "compustat.sas7bdat", keepusing(at sale) nogen join(LEFT)}{p_end}

{pstd}{bf:All combinations of two datasets}{p_end}
{phang2}{cmd:. pmerge using "dates.dta", keepusing(date) nogen join(CROSS)}{p_end}
{hline}

{marker requirements}{...}
{title:Requirements}

{pstd}1. Stata 16.0 or later (Python integration required){p_end}
{pstd}2. Python 3.8+ with the {bf:duckdb} package installed{p_end}
{pstd}3. {cmd:pq} command installed ({browse "https://github.com/jrothbaum/stata_parquet_io":github.com/jrothbaum/stata_parquet_io}){p_end}
{pstd}4. Python path configured in Stata: {cmd:set python_exec "path/to/python.exe", permanently}{p_end}

{marker author}{...}
{title:Author}

{pstd}1. 公众号：凯恩斯学计量{p_end}
{pstd}2. Claude Opus 4.6{p_end}

{phang}{p_end}
