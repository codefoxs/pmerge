*! Version 0.2.0 SQL-style merge for Stata, powered by DuckDB.
* 流程：只把条件列和行号写成临时 parquet -> DuckDB 算出行号对照表 -> 主表留在内存，
* 按行号搬入 using 的列。临时文件和 frame 都用 Stata 的 temp 机制，出错也自动清理。

cap program drop pmerge
program define pmerge, rclass
    version 16.0

    syntax [anything(name=on_cond)] using/, [KEEPUsing(string) JOINtype(string) ///
        KEEPCase(string) WHERE(string asis) NOGENerate GENerate(name)        ///
        UNIQue(string) VERBose]

    if "`keepusing'" == "" & "`keepcase'" == "" {
        di as err "must specify at least one of keepusing() or keepcase()"
        exit 198
    }
    if "`nogenerate'" != "" & "`generate'" != "" {
        di as err "options nogenerate and generate() may not be combined"
        exit 198
    }
    if "`nogenerate'" == "" & "`generate'" == "" local generate "_merge"
    if !inlist("`unique'", "", "using", "master", "both") {
        di as err "unique() must be using, master or both"
        exit 198
    }
    if "`jointype'" == "" {
        local jointype "LEFT"
        di as txt "note: jointype() not specified; LEFT join used"
    }

    * using 的格式由扩展名决定；没有扩展名时按 Stata 习惯补 .dta，
    * 其他扩展名（如 tempfile 的 .tmp）按 .dta 试读
    local using = subinstr(`"`using'"', "\", "/", .)
    local fname = substr(`"`using'"', strrpos(`"`using'"', "/") + 1, .)
    local ext ""
    if strpos(`"`fname'"', ".") {
        local ext = lower(substr(`"`fname'"', strrpos(`"`fname'"', ".") + 1, .))
    }
    if "`ext'" == "" {
        cap confirm file `"`using'"'
        if _rc local using `"`using'.dta"'
    }
    local pm_direct = "`ext'" == "parquet"
    if !strpos(`"`using'"', "://") & !(`pm_direct' & ustrregexm(`"`using'"', "[*?\[]")) {
        confirm file `"`using'"'
    }

    _pmerge_findpy
    local py `"`r(fn)'"'

    tempname fu fp
    tempfile master_pq using_pq output_pq
    foreach f in master_pq using_pq output_pq {
        local `f' = subinstr("``f''", "\", "/", .)
    }

    * ---- 两侧变量名 ----
    qui describe, varlist
    local pm_a_vars `r(varlist)'
    if "`pm_a_vars'" == "" {
        di as err "no variables defined"
        exit 111
    }
    local N0 = _N
    if `pm_direct' local using_pq `"`using'"'
    else if "`ext'" == "csv" {
        frame create `fu'
        frame `fu' {
            qui pq use_csv using `"`using'"', clear
            qui describe, varlist
            local pm_b_vars `r(varlist)'
        }
    }
    else if inlist("`ext'", "sas7bdat", "sav") {
        * 这里只取变量名和日期格式，数据在解析选项后由 import 读入
        local reader = cond("`ext'" == "sav", "spss", "sas")
        frame create `fp'
        frame `fp' {
            cap qui pq use_`reader' using `"`using'"', clear in(1/1)
            if _rc | c(k) == 0 qui import `reader' using "`using'", clear case(preserve)
            qui describe, varlist
            local pm_b_vars `r(varlist)'
            foreach v of local pm_b_vars {
                local f : format `v'
                if substr("`f'", 1, 2) == "%t" local pm_hint `pm_hint' `v' `f'
            }
        }
        frame drop `fp'
    }
    else {
        cap qui describe using `"`using'"', varlist
        if _rc {
            if inlist("`ext'", "dta", "") describe using `"`using'"', short
            di as err "unsupported file format: .`ext'"
            di as err "supported formats: .dta .parquet .sas7bdat .sav .csv"
            exit 198
        }
        local pm_b_vars `r(varlist)'
    }

    * ---- 解析选项 ----
    local sql_on `on_cond'
    local where_clause `where'
    local keepusing_vars `keepusing'
    local keepcase_vars `keepcase'
    local merge_var `generate'
    local pm_tmpdir "`c(tmpdir)'"
    python script `"`py'"', args(plan)
    if `"`pm_error'"' != "" {
        di as err `"pmerge: `pm_error'"'
        exit `pm_rc'
    }

    * ---- 导出条件列和行号 ----
    if !`pm_direct' {
        cap confirm frame `fu'
        if _rc {
            if "`pm_b_load'" == "" gettoken pm_b_load : pm_b_vars
            frame create `fu'
            if "`reader'" == "" frame `fu': qui use `pm_b_load' using `"`using'"', clear
            else frame `fu': _pmerge_import `reader' "`using'" "`pm_b_load'" "`pm_hint'"
        }
        frame `fu': _pmerge_export "`using_pq'" 1 `pm_b_refs'
    }
    _pmerge_export "`master_pq'" `pm_period' `pm_a_refs'

    * ---- 连接 ----
    python script `"`py'"', args(run)
    if `"`pm_error'"' != "" {
        di as err `"pmerge: `pm_error'"'
        exit `pm_rc'
    }
    if `"`pm_type_warn'"' != "" {
        di as res "warning: string compared with numeric: `pm_type_warn'"
        di as res `"         the string is converted silently, so "001" and "1" both match 1"'
    }
    if inlist("`unique'", "using", "both") & `pm_dup_a' > 0 {
        di as err "`pm_dup_a' master observations match more than one using observation"
        exit 459
    }
    if inlist("`unique'", "master", "both") & `pm_dup_b' > 0 {
        di as err "`pm_dup_b' using observations match more than one master observation"
        exit 459
    }

    frame create `fp'
    frame `fp': qui pq use "`output_pq'", clear
    local fsrc = cond(`pm_direct', "`fp'", "`fu'")
    * parquet 里若有 pq save, statametadata 存的标签和格式，先补到 fp 的列上
    if `pm_direct' & "`pm_b_src'" != "" {
        frame `fp': python script `"`py'"', args(labels)
    }

    * keepcase 两侧类型不同就无法合并，趁主表还没动先报错
    forvalues k = 1/`pm_nk' {
        forvalues j = 1/2 {
            local s : word `=2*`j'-1' of `pm_k`k''
            local v : word `=2*`j'' of `pm_k`k''
            if "`s'" == "a" cap confirm string variable `v'
            else frame `fsrc': cap confirm string variable `v'
            local str`j' = _rc == 0
        }
        if `str1' != `str2' {
            di as err "keepcase(): cannot combine string and numeric variables (`pm_k`k'')"
            exit 106
        }
    }

    * ---- 组装：此后才改动内存中的数据 ----
    foreach v of local pm_b_src {
        tempvar t
        local b_tmp `b_tmp' `t'
    }
    nobreak {
        mata: _pmerge_assemble("`fp'", "`fsrc'", `pm_direct', "`generate'")

        * keepcase：第一列非缺失取第一列，否则取第二列
        forvalues k = 1/`pm_nk' {
            forvalues j = 1/2 {
                local s : word `=2*`j'-1' of `pm_k`k''
                local v`j' : word `=2*`j'' of `pm_k`k''
                if "`s'" == "b" {
                    local p : list posof "`v`j''" in pm_b_src
                    local v`j' : word `p' of `b_tmp'
                }
            }
            tempvar kc`k'
            qui clonevar `kc`k'' = `v1'
            local t1 : type `v1'
            local t2 : type `v2'
            * replace 不会把 float 升为 double，须先转换以免丢精度
            if "`t2'" == "double" | inlist("`t1' `t2'", "float long", "long float") {
                qui recast double `kc`k''
            }
            qui replace `kc`k'' = `v2' if mi(`kc`k'') & !mi(`v2')
        }
        mata: _pmerge_finish("`generate'")
    }
    if "`generate'" != "" {
        * 用户自己的标签可能也叫 _m_lbl，内容不同时换名，不覆盖
        local lb _m_lbl
        local k 0
        while 1 {
            cap label list `lb'
            if _rc continue, break
            if `"`: label `lb' 1'"' == "master only" & `"`: label `lb' 2'"' == "using only" ///
                & `"`: label `lb' 3'"' == "matched" continue, break
            local lb _m_lbl_`++k'
        }
        label define `lb' 1 "master only" 2 "using only" 3 "matched", replace
        label values `generate' `lb'
    }

    * ---- 报告 ----
    if `"`pm_notes'"' != "" di as txt `"note: renamed `pm_notes'"'
    if "`generate'" != "" {
        di as txt _n "    Result                      Number of obs"
        di as txt "    -----------------------------------------"
        di as txt "    Not matched (master only)    " as res %12.0fc `pm_n1'
        di as txt "    Not matched (using only)     " as res %12.0fc `pm_n2'
        di as txt "    Matched                      " as res %12.0fc `pm_n3'
        di as txt "    -----------------------------------------"
        di as txt "    Total                        " as res %12.0fc `pm_n'
    }
    foreach x in N0 pm_n pm_dup_a {
        local s_`x' = strtrim(string(``x'', "%20.0fc"))
    }
    di as txt "(`pm_join' join: " as res "`s_N0'" as txt " master obs -> " ///
        as res "`s_pm_n'" as txt " obs)"
    if `pm_dup_a' > 0 & "`pm_join'" != "CROSS" {
        di as txt "note: " as res "`s_pm_dup_a'" as txt ///
            " master obs matched more than one using obs and were duplicated"
    }

    return local sql `"`pm_sql'"'
    return local jointype "`pm_join'"
    return scalar N_dup_using = `pm_dup_b'
    return scalar N_dup_master = `pm_dup_a'
    return scalar N_matched = `pm_n3'
    return scalar N_using_only = `pm_n2'
    return scalar N_master_only = `pm_n1'
    return scalar N_master = `N0'
    return scalar N = `pm_n'
end


* 读 SAS、SPSS：用 Stata 自带的 import。pq 虽快，但 SAS 的行顺序每次不同，
* SPSS 里带值标签的数值会变成字符，两者都会让合并结果出错。import 不认复合引号。
cap program drop _pmerge_import
program define _pmerge_import
    args reader using vars hint
    cap qui import `reader' `vars' using "`using'", clear case(preserve)
    if _rc {
        qui import `reader' using "`using'", clear case(preserve)
        keep `vars'
    }
    if "`reader'" == "spss" {
        * import 把 SPSS 的各种日期都读成毫秒，按原来的显示格式换回日、月、季、周
        qui ds, has(format %tc*)
        foreach v in `r(varlist)' {
            local f : format `v'
            local d ""
            if strpos("`f'", "HH") continue
            else if substr("`f'", 1, 4) == "%tcq" local d q
            else if substr("`f'", 1, 5) == "%tcww" local d w
            else if strpos(lower("`f'"), "dd") local d d
            else if strpos("`f'", "Mon") local d m
            if "`d'" == "" continue
            if "`d'" == "d" qui replace `v' = dofc(`v')
            else qui replace `v' = `d'ofd(dofc(`v'))
            qui recast long `v'
            format `v' %t`d'
        }
        exit
    }
    * SAS：import 不认识的日期格式会读成普通数值，按 pq 识别的补上；SAS 以秒计时，Stata 以毫秒
    while "`hint'" != "" {
        gettoken v hint : hint
        gettoken f hint : hint
        cap confirm numeric variable `v'
        if _rc continue
        local now : format `v'
        if substr("`now'", 1, 2) == "%t" continue
        if substr("`f'", 1, 3) != "%td" {
            qui recast double `v'
            qui replace `v' = `v' * 1000
        }
        format `v' `f'
    }
end


* 把条件列和行号写成 parquet。%tm、%tq、%ty 等不是日历日期，pq 却会当成日期写出，
* 与没有格式的数值就无法比较；strip 为 1 时临时去掉这些格式，按 Stata 数值写出。
cap program drop _pmerge_export
program define _pmerge_export
    gettoken file 0 : 0
    gettoken strip vars : 0
    tempvar row
    qui gen double `row' = _n
    nobreak {
        if `strip' {
            foreach v of local vars {
                local f : format `v'
                if ustrregexm("`f'", "^%-?t[^cCd]") {
                    local period `period' `v'
                    local fmts `fmts' `f'
                    format `v' %18.0g
                }
            }
        }
        cap noi break qui pq save `vars' `row' using "`file'", replace
        local rc = _rc
        foreach v of local period {
            gettoken f fmts : fmts
            format `v' `f'
        }
        drop `row'
    }
    if `rc' exit `rc'
end


* 定位 pmerge.py：先看 ado 同目录（开发版），再看 net install 的 py/ 目录
cap program drop _pmerge_findpy
program define _pmerge_findpy, rclass
    qui findfile pmerge.ado
    local dir = subinstr(`"`r(fn)'"', "\", "/", .)
    local dir = substr(`"`dir'"', 1, strrpos(`"`dir'"', "/"))
    foreach f in "`dir'pmerge.py" "`dir'../py/pmerge.py" ///
        "`c(sysdir_plus)'py/pmerge.py" "`c(sysdir_personal)'py/pmerge.py" {
        cap confirm file `"`f'"'
        if !_rc {
            local py `"`f'"'
            continue, break
        }
    }
    if `"`py'"' == "" {
        di as err "pmerge.py not found; reinstall pmerge"
        exit 601
    }
    return local fn `"`py'"'
end


version 16.0
mata:

// 值标签搬到主表：同名且内容相同则共用，内容不同则改名为 xxx_1
string scalar _pmerge_label(string scalar name, string scalar fsrc,
                            string scalar fmain)
{
    real colvector v, v0
    string colvector t, t0
    string scalar out
    real scalar k, has

    v = v0 = J(0, 1, .)
    t = t0 = J(0, 1, "")
    st_framecurrent(fsrc)
    has = st_vlexists(name)
    if (has) st_vlload(name, v, t)
    st_framecurrent(fmain)

    out = name
    k = 0
    while (st_vlexists(out)) {
        if (has) {
            st_vlload(out, v0, t0)
            if (v == v0 & t == t0) return(out)
        }
        k++
        out = usubstr(name, 1, 31 - strlen(strofreal(k))) + "_" + strofreal(k)
    }
    if (has) st_vlmodify(out, v, t)
    return(out)
}

// 主表行按对照表增删到位，再按行号写入 using 的列（临时名）和合并指示变量
void _pmerge_assemble(string scalar fp, string scalar fsrc, real scalar direct,
                      string scalar gen)
{
    string scalar fmain, cnt, row, type, fmt, lbl, vl
    string rowvector src, tmp
    real colvector ra, rb, c, at, from
    real scalar N, M, m, i, j, v, same
    transmorphic colvector x
    string scalar vlout

    fmain = st_framecurrent()
    N = st_nobs()
    st_framecurrent(fp)
    ra = st_data(., "ra")
    rb = st_data(., "rb")
    st_framecurrent(fmain)

    M = rows(ra)
    m = M ? sum(ra :< .) : 0
    if (M > 1) {
        if (any(ra[|2 \ M|] :< ra[|1 \ M - 1|])) {
            errprintf("pmerge: internal error, join result is not in master order\n")
            exit(459)
        }
    }

    // 主表每行恰好出现一次时（LEFT 且无重复匹配）完全不动
    same = (m == N)
    if (same & N > 0) same = (ra[|1 \ N|] == (1::N))
    if (!same) {
        c = J(N, 1, 0)
        for (i = 1; i <= m; i++) c[ra[i]] = c[ra[i]] + 1
        cnt = st_tempname()
        row = st_tempname()
        st_store(., st_addvar("double", cnt), c)
        st_store(., st_addvar("double", row), (1::N))
        stata("qui keep if " + cnt)
        if (max(c) > 1) {
            stata("qui expand " + cnt)
            stata("sort " + row + ", stable")
        }
        st_dropvar((cnt, row))
    }
    if (M > m) {
        st_addobs(M - m)
        // 新行的键是空的，原来的"已排序"标记不再成立；按行号重排一次以清除标记
        row = st_tempname()
        st_store(., st_addvar("double", row), (1::M))
        stata("sort " + row)
        st_dropvar(row)
    }

    src = tokens(st_local("pm_b_src"))
    tmp = tokens(st_local("b_tmp"))
    at = M ? selectindex(rb :< .) : J(0, 1, .)
    if (!cols(at)) at = J(0, 1, .)  // 结果只有一行时 selectindex 返回 1x0
    from = direct ? at : rb[at]
    for (j = 1; j <= cols(src); j++) {
        st_framecurrent(fsrc)
        v = _st_varindex(src[j])
        if (v >= .) {
            st_framecurrent(fmain)
            errprintf("pmerge: a using column has a type Stata cannot hold\n")
            exit(459)
        }
        type = st_vartype(v)
        fmt = st_varformat(v)
        lbl = st_varlabel(v)
        vl = st_isnumvar(v) ? st_varvaluelabel(v) : ""
        if (st_isnumvar(v)) x = st_data(., v)
        else x = st_sdata(., v)
        st_framecurrent(fmain)

        v = st_addvar(type, tmp[j])
        if (rows(at)) {
            if (st_isnumvar(v)) st_store(at, v, x[from, 1])
            else st_sstore(at, v, x[from, 1])
        }
        st_varformat(v, fmt)
        st_varlabel(v, lbl)
        if (vl != "") {
            vlout = _pmerge_label(vl, fsrc, fmain)
            st_varvaluelabel(v, vlout)
        }
    }

    if (gen != "") {
        v = st_addvar("byte", st_tempname())
        if (M) st_store(., v, 3 :- 2 * (rb :>= .) :- (ra :>= .))
        st_local("m_tmp", st_varname(v))
    }
}

// 去掉不保留的列，临时名改为最终名，按 keepusing()/keepcase() 的顺序排列
void _pmerge_finish(string scalar gen)
{
    string rowvector kind, src, name, bsrc, btmp, cur, all, drop
    real scalar i, n
    string scalar t

    kind = tokens(st_local("pm_o_kind"))
    src = tokens(st_local("pm_o_src"))
    name = tokens(st_local("pm_o_name"))
    bsrc = tokens(st_local("pm_b_src"))
    btmp = tokens(st_local("b_tmp"))
    n = cols(kind)
    cur = src
    for (i = 1; i <= n; i++) {
        if (kind[i] == "b") cur[i] = btmp[selectindex(bsrc :== src[i])]
        else if (kind[i] == "k") cur[i] = st_local("kc" + src[i])
        else if (src[i] != name[i]) {
            t = st_tempname()
            st_varrename(src[i], t)
            cur[i] = t
        }
    }
    if (gen != "") {
        cur = cur, st_local("m_tmp")
        name = name, gen
        n++
    }

    all = st_varname(1..st_nvar())
    drop = J(1, 0, "")
    for (i = 1; i <= cols(all); i++) {
        if (!anyof(cur, all[i])) drop = drop, all[i]
    }
    if (cols(drop)) st_dropvar(drop)
    for (i = 1; i <= n; i++) {
        if (cur[i] != name[i]) st_varrename(cur[i], name[i])
    }
    if (st_varname(1..st_nvar()) != name) stata("order " + invtokens(name))
}
end
