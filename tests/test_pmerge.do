* pmerge 回归测试。用法：在 Stata 中  do "<仓库路径>/tests/test_pmerge.do" "<仓库路径>"
* 数据全部写在系统临时目录，结束后删除；任何一条 assert 失败即停止。
args repo
if `"`repo'"' == "" local repo `"`c(pwd)'"'
clear all
adopath ++ `"`repo'"'
discard
qui findfile pmerge.ado
di as txt "testing `r(fn)'"

tempfile stub
local d = subinstr("`stub'", "\", "/", .) + "_dir"
mkdir "`d'"
local back `"`c(pwd)'"'
cd "`d'"

* ---------------------------------------------------------------- 测试数据
clear
input id x
1 10
. 20
3 30
end
label data "master data"
save m, replace
clear
input id z
1 100
. 200
4 400
end
save u, replace

* ---------------------------------------------------------------- 1 _merge
use m, clear
pmerge "a.id=b.id" using "u.dta", keepusing(z) join(FULL)
assert r(N) == 5 & r(N_matched) == 1 & r(N_master_only) == 2 & r(N_using_only) == 2
assert _merge == cond(_n == 1, 3, cond(_n <= 3, 1, 2))
assert x == _n * 10 in 1/3
assert mi(x) in 4/5
di as res "PASS 1a: 缺失键的主表行是 1，不是 2"

clear
input id step
1 .
2 5
end
save m2, replace
clear
input id z
1 7
2 8
end
save u2, replace
use m2, clear
pmerge "(a.step IS NULL OR a.step=2) AND a.id=b.id" using "u2.dta", keepusing(z) join(FULL)
assert _merge == 3 & z == 7 if id == 1
assert _merge == 1 & mi(z) if id == 2
di as res "PASS 1b: 条件里首个变量为空的匹配行是 3"

foreach j in LEFT RIGHT INNER FULL {
    use m, clear
    pmerge "a.id=b.id" using "u.dta", keepusing(z) join(`j')
    local want = cond("`j'" == "LEFT", 3, cond("`j'" == "RIGHT", 3, cond("`j'" == "INNER", 1, 5)))
    assert _N == `want' & r(N) == `want'
    qui count if _merge == 3
    assert r(N) == 1
}
di as res "PASS 1c: 四种 JOIN 都能生成 _merge"

use m, clear
gen _merge = 3
cap noi pmerge "a.id=b.id" using "u.dta", keepusing(z)
assert _rc == 110
assert _N == 3 & _merge == 3
pmerge "a.id=b.id" using "u.dta", keepusing(z) gen(mg)
assert _merge == 3 & mg == cond(_n == 1, 3, 1)
di as res "PASS 1d: 已有 _merge 时报错且数据不变"

* ---------------------------------------------------------------- 2 默认 LEFT
use m, clear
pmerge "a.id=b.id" using "u.dta", keepusing(z) nogen
assert _N == 3 & "`r(jointype)'" == "LEFT"
di as res "PASS 2: 默认 LEFT"

* ---------------------------------------------------------------- 3 唯一性
clear
input id z
1 5
1 6
2 7
end
save udup, replace
clear
input id x
1 10
2 20
end
save mdup, replace
cap noi pmerge "a.id=b.id" using "udup.dta", keepusing(z) nogen unique(using)
assert _rc == 459
assert _N == 2 & c(k) == 2
pmerge "a.id=b.id" using "udup.dta", keepusing(z) nogen unique(master)
assert _N == 3 & r(N_dup_master) == 1 & r(N_dup_using) == 0
assert id[1] == 1 & id[2] == 1 & id[3] == 2 & z[1] == 5 & z[2] == 6 & z[3] == 7
use udup, clear
cap noi pmerge "a.id=b.id" using "mdup.dta", keepusing(x) nogen unique(master)
assert _rc == 459
di as res "PASS 3: unique() 与重复匹配计数"

* ---------------------------------------------------------------- 4 标签、类型、扩展缺失值
clear
set obs 3
gen id = _n
gen byte size = _n
label define sz 1 "small" 2 "mid"
label values size sz
label var size "master size"
gen double big = 0.1 + _n
gen e = .a in 1
gen strL note = "n" + string(_n)
note size: keep me
save lm, replace
clear
set obs 3
gen id = _n
gen int size = _n * 100
label define sz 100 "hundred"
label values size sz
label var size "using size"
format size %9.1f
gen e2 = .b in 2
gen same = 1
label define yn 1 "yes"
label values same yn
gen strL txt = "t" + string(_n)
save lu, replace

use lm, clear
pmerge "a.id=b.id" using "lu.dta", keepusing(a.id b.size) nogen
assert "`: variable label size'" == "using size"
assert "`: format size'" == "%9.1f"
assert "`: type size'" == "int"
assert "`: label (size) 100'" == "hundred"
di as res "PASS 4a: 只留 using 的同名列时标签来自 using"

use lm, clear
pmerge "a.id=b.id" using "lu.dta", keepusing(size e2 same txt) nogen
assert "`: variable label size'" == "master size" & "`: variable label size_1'" == "using size"
assert "`: label (size) 1'" == "small" & "`: label (size_1) 100'" == "hundred"
assert "`: value label size_1'" == "sz_1" & "`: value label same'" == "yn"
assert e == .a in 1
assert e2 == .b in 2
assert big == 0.1 + _n
assert "`: type big'" == "double" & "`: type note'" == "strL" & "`: type txt'" == "strL"
assert txt == "t" + string(_n) & note == "n" + string(_n)
assert `"`size[note1]'"' == "keep me"
di as res "PASS 4b: 类型、扩展缺失值、strL、notes 保留"

* ---------------------------------------------------------------- 5 类型不同给警告
clear
input str3 gvkey x
"001" 1
"1" 2
end
save ms, replace
clear
input gvkey z
1 9
end
save un, replace
use ms, clear
log using "warn.log", text replace name(w)
pmerge "a.gvkey=b.gvkey" using "un.dta", keepusing(z) nogen
log close w
mata: st_local("hit", strofreal(any(strpos(cat("warn.log"), "warning: string compared with numeric"))))
assert `hit' == 1
di as res "PASS 5: 字符与数值比较有警告"

* ---------------------------------------------------------------- 6 临时文件
mata: st_local("has", strofreal(direxists(".pmerge_parquet")))
assert `has' == 0
use m, clear
qui frames dir
local f0 `r(frames)'
cap noi pmerge "a.id = nosuch(b.id)" using "u.dta", keepusing(z)
assert _rc == 198
qui frames dir
assert "`r(frames)'" == "`f0'"
assert _N == 3 & c(k) == 2
di as res "PASS 6: 工作目录不留文件，出错后数据与 frame 不变"

* ---------------------------------------------------------------- 7 using 文件名
tempfile tf
use u, clear
qui save "`tf'"
use m, clear
pmerge "a.id=b.id" using "`tf'", keepusing(z) nogen
assert z == 100 in 1
use m, clear
pmerge "a.id=b.id" using u, keepusing(z) nogen
assert z == 100 in 1
use u, clear
qui save "it's a.b file.dta", replace
qui pq save using "it's a.b file.parquet", replace
foreach e in dta parquet {
    use m, clear
    pmerge "a.id=b.id" using "it's a.b file.`e'", keepusing(z) nogen
    assert z == 100 in 1
}
use m, clear
cap noi pmerge "a.id=b.id" using "nofile.dta", keepusing(z) nogen
assert _rc == 601
file open h using "bad.txt", write text
file write h "hello"
file close h
cap noi pmerge "a.id=b.id" using "bad.txt", keepusing(z) nogen
assert _rc == 198
di as res "PASS 7: tempfile、无扩展名、特殊字符文件名"

* ---------------------------------------------------------------- 8 通配符与区间
clear
set obs 2
gen id = _n
gen c_a = 1
gen c_b = 2
gen q1 = 3
gen q2 = 4
gen q3 = 5
save uw, replace
foreach spec in "c_*" "b.c_*" "c_?" {
    use mdup, clear
    pmerge "a.id=b.id" using "uw.dta", keepusing(`spec') nogen
    qui ds
    assert "`r(varlist)'" == "id x c_a c_b"
}
foreach spec in "q1-q3" "b.q1 - b.q3" "q1-q3 q2" {
    use mdup, clear
    pmerge "a.id=b.id" using "uw.dta", keepusing(`spec') nogen
    qui ds
    assert "`r(varlist)'" == "id x q1 q2 q3"
}
use mdup, clear
cap noi pmerge "a.id=b.id" using "uw.dta", keepusing(zz*) nogen
assert _rc == 111
use mdup, clear
pmerge "a.id=b.id" using "uw.dta", keepusing(b.*) nogen
qui ds
assert "`r(varlist)'" == "id x id_1 c_a c_b q1 q2 q3"
di as res "PASS 8: 通配符与区间"

* ---------------------------------------------------------------- 9 CROSS / where
use mdup, clear
pmerge using "u2.dta", keepusing(z) join(CROSS) nogen
assert _N == 4 & x[1] == 10 & x[2] == 10 & z[1] == 7 & z[2] == 8
use mdup, clear
pmerge using "u2.dta", keepusing(z) join(CROSS) nogen where(b.z > a.id + 6)
assert _N == 1
cap noi pmerge "a.id=b.id" using "u2.dta", keepusing(z) join(CROSS) nogen
assert _rc == 198
cap noi pmerge "a.id=b.id" using "u2.dta", keepusing(z) join(LEFTT) nogen
assert _rc == 198
cap noi pmerge using "u2.dta", keepusing(z) join(LEFT) nogen
assert _rc == 198
di as res "PASS 9: CROSS 与 jointype 校验"

* ---------------------------------------------------------------- 10 keepcase
use m, clear
pmerge "a.id=b.id" using "u.dta", keepusing(a.x b.z) keepcase(a.id b.id id) join(FULL)
qui ds
assert "`r(varlist)'" == "id x z _merge"
assert id == 4 if z == 400
use m, clear
pmerge "a.id=b.id" using "u.dta", keepcase(a.id b.id) join(FULL)
qui ds
assert "`r(varlist)'" == "id x _merge"
use m, clear
cap noi pmerge "a.id=b.id" using "u.dta", keepusing(z) keepcase(a.id b.id new extra)
assert _rc == 198
cap noi pmerge "a.id=b.id" using "u.dta", keepusing(z) keepcase(a.id b.id x)
assert _rc == 110
clear
set obs 1
gen k = 1
gen float v = .
save kf, replace
clear
set obs 1
gen k = 1
gen double v = 0.1
gen str3 s = "abc"
save kd, replace
use kf, clear
pmerge "a.k=b.k" using "kd.dta", keepcase(a.v b.v) nogen
assert v == 0.1
use kf, clear
cap noi pmerge "a.k=b.k" using "kd.dta", keepcase(a.v b.s w) nogen
assert _rc == 106
assert c(k) == 2
di as res "PASS 10: keepcase 报错、精度与类型"

* ---------------------------------------------------------------- 11 变量名
clear
set obs 2
gen id代码 = _n
gen 名称 = "甲" in 1
gen a2345678901234567890123456789012 = 1
save cm, replace
clear
set obs 2
gen id代码 = _n
gen 数值 = _n * 5
gen a2345678901234567890123456789012 = 2
save cu, replace
use cm, clear
pmerge "a.id代码=b.id代码" using "cu.dta", keepusing(数值 a2345678901234567890123456789012)
assert 数值 == _n * 5 & _merge == 3
assert a2345678901234567890123456789012 == 1 & a23456789012345678901234567890_1 == 2
di as res "PASS 11: 中英混合变量名与 32 字符上限"

* ---------------------------------------------------------------- 12 字符串字面量、不带前缀
use cm, clear
pmerge "a.id代码=b.id代码 AND a.名称 <> 'a.nosuch'" using "cu.dta", keepusing(数值) nogen
assert 数值 == 5 in 1
use mdup, clear
pmerge "a.id=b.id AND z = 8" using "u2.dta", keepusing(z) nogen
assert mi(z[1]) & z[2] == 8
di as res "PASS 12: 字面量不当作列引用，不带前缀的列可用"

* ---------------------------------------------------------------- 13 空数据
use m, clear
pmerge "a.id=b.id AND a.id > 99" using "u.dta", keepusing(z) nogen join(INNER)
assert _N == 0
confirm variable id x z
foreach e in dta parquet {
    use u, clear
    qui keep if 0
    if "`e'" == "dta" save u0, replace emptyok
    else qui pq save using "u0.parquet", replace
    use m, clear
    pmerge "a.id=b.id" using "u0.`e'", keepusing(z)
    assert _N == 3 & _merge == 1 & mi(z)
}
use m, clear
qui keep if 0
pmerge "a.id=b.id" using "u.dta", keepusing(z) join(FULL)
assert _N == 3 & _merge == 2
di as res "PASS 13: 空主表、空 using、无匹配"

* ---------------------------------------------------------------- 14 各种格式
clear
set obs 3
gen id = _n
gen z = _n * 1.5
gen str2 s = "s" + string(_n)
save f, replace
qui pq save using "f.parquet", replace
export delimited using "f.csv", replace
export spss using "f.sav", replace
foreach e in dta parquet csv sav {
    clear
    set obs 4
    gen id = 5 - _n
    pmerge "a.id=b.id" using "f.`e'", keepusing(z s) keepcase(a.id b.id id) nogen
    assert id == 5 - _n
    assert z == id * 1.5 & s == "s" + string(id) if id <= 3
    assert mi(z) & mi(s) if id == 4
}
di as res "PASS 14: dta parquet csv sav"

* ---------------------------------------------------------------- 15 与原生 merge、joinby 逐值对照
clear
set seed 7
set obs 50000
gen long id = ceil(runiform() * 30000)
gen year = 2000 + mod(_n, 10)
gen double w = rnormal()
gen s = "g" + string(mod(_n, 97))
sort w
gen long ord = _n
save bigm, replace
clear
set obs 30000
gen long id = _n * 2
gen v = rnormal()
gen t = "t" + string(_n)
expand 10
bys id: gen year = 1999 + _n
save bigu, replace
foreach e in dta parquet {
    if "`e'" == "parquet" {
        use bigu, clear
        qui pq save using "bigu.parquet", replace
    }
    use bigm, clear
    pmerge "a.id=b.id AND a.year=b.year" using "bigu.`e'", keepusing(v t) join(FULL) ///
        keepcase(a.id b.id | a.year b.year) unique(using)
    assert ord == _n if _merge != 2
    sort id year ord
    order id year w s ord v t _merge
    save p, replace
    use bigm, clear
    qui merge m:1 id year using bigu, keepusing(v t)
    sort id year ord
    label drop _all
    order id year w s ord v t _merge
    qui recode _merge (4 5 = 3)
    cf _all using p
}
use bigm, clear
pmerge "a.id=b.id AND b.year>=a.year-2 AND b.year<=a.year" using "bigu.dta", ///
    keepusing(b.year v) join(INNER) nogen
sort ord year_1
save p, replace
use bigu, clear
ren year year_1
save bigu1, replace
use bigm, clear
joinby id using bigu1
qui keep if inrange(year_1, year - 2, year)
sort ord year_1
keep id year w s ord year_1 v
order id year w s ord year_1 v
cf _all using p
di as res "PASS 15: 与 merge、joinby 逐值一致，主表顺序不变"

* ---------------------------------------------------------------- 16 日期键
clear
qui set obs 24
gen m = tm(2019m12) + _n
gen y = 2000 + _n
gen d = td(01jan2020) + _n
gen v = _n
gen mi = m
gen yi = y
gen di = d
format m %tm
format y %ty
format d %td
save dk, replace
pq save using "dk.parquet", replace
drop v
save dm, replace
foreach f in dta parquet {
    foreach x in m y d {
        foreach p in "`x' `x'" "`x' `x'i" "`x'i `x'" {
            * 从 pq 写的 parquet 看不出 DATE 原来是日还是月，三种搭配都要对上
            gettoken l r : p
            local r = strtrim("`r'")
            use dm, clear
            pmerge "a.`l'=b.`r'" using "dk.`f'", keepusing(v) nogen join(LEFT)
            assert v == _n
            assert "`: format m'" == "%tm" & "`: format y'" == "%ty" & "`: format d'" == "%td"
            use dm, clear
            pmerge "a.`l'=b.`r'+1" using "dk.`f'", keepusing(v) nogen join(LEFT)
            assert v == _n - 1 if _n > 1
            assert mi(v) in 1
        }
    }
}
use dm, clear
pmerge "a.y=b.y AND a.y>=2010" using "dk.dta", keepusing(v b.m) nogen join(LEFT)
assert v == _n if y >= 2010
assert mi(v) if y < 2010
assert "`: format m_1'" == "%tm"
use dm, clear
pmerge "a.d=b.d AND a.d>=DATE '2020-01-10' AND year(a.d)=2020" using "dk.dta", keepusing(v) nogen join(LEFT)
assert v == _n if d >= td(10jan2020)
assert mi(v) if d < td(10jan2020)
di as res "PASS 16: 日期键：带格式与不带格式、滞后一期"

* ---------------------------------------------------------------- 17 排序标记
clear
input str2 id v
"a" 1
"c" 3
end
save su, replace
clear
input str2 id x
"b" 1
"d" 2
end
sort id
pmerge "a.id=b.id" using "su.dta", keepusing(v) nogen join(FULL)
assert _N == 4 & "`: sortedby'" == ""
cap by id: gen n = _n
assert _rc == 5
di as res "PASS 17: 追加 using 独有行后清除已排序标记"

* ---------------------------------------------------------------- 18 值标签
use m, clear
label define _m_lbl 1 "mine"
gen g = 1
label values g _m_lbl
pmerge "a.id=b.id" using "u.dta", keepusing(z) join(LEFT)
assert "`: label (g) 1'" == "mine"
assert "`: label (_merge) 3'" == "matched"
di as res "PASS 18: 不覆盖用户的 _m_lbl"

* ---------------------------------------------------------------- 19 嵌套类型
clear
qui set obs 3
gen double id = _n
python:
import duckdb
duckdb.sql("COPY (SELECT i::DOUBLE AS id, [i] AS l, i * 2 AS y, (i + 0.25)::DECIMAL(9,2) AS dec FROM range(1, 4) t(i)) TO 'nest.parquet'")
end
cap noi pmerge "a.id=b.id" using "nest.parquet", keepusing(*) nogen join(LEFT)
assert _rc == 109 & c(k) == 1
pmerge "a.id=b.id" using "nest.parquet", keepusing(y dec) nogen join(LEFT)
assert y == 2 * _n & dec == _n + 0.25
di as res "PASS 19: Stata 存不下的列报错，不静默变缺失"

* ---------------------------------------------------------------- 20 标签与日期
clear
qui set obs 5
gen id = _n
gen g = _n
replace g = .a in 5
label define gl 1 "low" 2 `"it's "mid""' .a "refused"
label values g gl
label variable g `"Group "A" \`x'"'
gen m = tm(2020m1) + _n
gen q = tq(2020q1) + _n
gen w = tw(2020w1) + _n
gen d = td(01jan2020) + _n
gen double c = tc(01jan2020 10:00:00) + _n * 1000
foreach x in m q w d c {
    format `x' %t`x'
    label variable `x' "`x' label"
}
gen str5 s = "s" + string(_n)
label variable s "string"
save lb, replace
pq save using "lb.parquet", replace statametadata
export spss using "lb.sav", replace
keep id
label drop gl
save lm2, replace
foreach f in dta parquet sav {
    use lm2, clear
    pmerge "a.id=b.id" using "lb.`f'", keepusing(g m q w d c s) nogen join(LEFT)
    foreach x in m q w d c {
        assert "`: format `x''" == "%t`x'" | ("`x'" == "c" & substr("`: format c'", 1, 3) == "%tc")
        if "`f'" != "sav" assert "`: variable label `x''" == "`x' label"
    }
    assert m == tm(2020m1) + _n & q == tq(2020q1) + _n & w == tw(2020w1) + _n
    assert d == td(01jan2020) + _n & c == tc(01jan2020 10:00:00) + _n * 1000
    assert g == _n in 1/4
    assert mi(g) in 5
    mata: assert(st_varlabel("g") == "Group " + char(34) + "A" + char(34) + " " + char(96) + "x'")
    decode g, gen(gs)
    assert gs == "low" in 1
    mata: assert(st_sdata(2, "gs") == "it's " + char(34) + "mid" + char(34))
}
* 条件里用到日期键
use lb, clear
keep id m
foreach f in dta parquet sav {
    use lb, clear
    keep id m
    pmerge "a.m=b.m" using "lb.`f'", keepusing(b.id) nogen join(LEFT)
    assert id_1 == id
}
* 带值标签的键在 .sav 里仍是数值
use lb, clear
keep g
pmerge "a.g=b.g" using "lb.sav", keepusing(s) nogen join(LEFT)
assert s == "s" + string(_n) in 1/4
di as res "PASS 20: dta、parquet、sav 的标签、值标签和日期格式"

* ---------------------------------------------------------------- 21 只有一行
foreach j in LEFT FULL INNER RIGHT {
    foreach k in 1 9 {
        clear
        qui set obs 1
        gen id = `k'
        pmerge "a.id=b.id" using "lb.dta", keepusing(g s) join(`j')
        local n = 1 * (`k' == 1 | inlist("`j'", "LEFT", "FULL")) + 5 * (inlist("`j'", "FULL", "RIGHT")) ///
            - (`k' == 1) * inlist("`j'", "FULL", "RIGHT")
        assert _N == `n'
        qui count if _merge == 3
        assert r(N) == (`k' == 1)
    }
}
di as res "PASS 21: 主表只有一行，匹配与不匹配"

cd `"`back'"'
local fl : dir "`d'" files "*"
foreach f of local fl {
    erase `"`d'/`f'"'
}
rmdir "`d'"
di as res _n "ALL PMERGE TESTS PASSED"
