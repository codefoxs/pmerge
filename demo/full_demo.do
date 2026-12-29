* pmerge 完整示例：数据在脚本里现造，整份运行或逐段运行都可以。
* 每段先 list 出结果供查看，再用 assert 核对预期；全部通过时最后显示 ALL DEMOS PASSED。
* 示例数据写在 Stata 临时目录的 pmerge_demo 文件夹，不影响当前项目。

* ---- 0 加载仓库里的 pmerge（改成你的路径；已 net install 新版的可删去这两行）----
adopath ++ "D:/Code/Github/pmerge"
discard
which pmerge

cap mkdir "`c(tmpdir)'/pmerge_demo"
cd "`c(tmpdir)'/pmerge_demo"

* ---- 示例数据 ----
* 主表 sa.dta：公司-年度，含 SA 指数和杠杆率
clear
input id year sa lev
1 2019 -3.1 .40
1 2020 -3.2 .42
2 2019 -2.8 .55
2 2020 -2.9 .57
3 2020 -3.5 .30
end
label variable sa "SA index"
label variable lev "Leverage"
save sa, replace

* using 表 ww.dta：公司 3 没有数据，多出公司 4；也有一个 lev，与主表同名
clear
input id year ww lev
1 2019 -.90 .41
1 2020 -.91 .43
2 2020 -.80 .58
4 2020 -.70 .20
end
label variable ww "WW index"
label variable lev "Leverage (WW file)"
save ww, replace
pq save using "ww.parquet", replace
export delimited using "ww.csv", replace

* ---- 1 LEFT JOIN：保留主表全部行，带入 ww ----
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", keepusing(ww) join(LEFT)
list, sepby(id)
assert _N == 5
assert _merge == 3 if !mi(ww)
assert _merge == 1 if mi(ww)
return list

* ---- 2 与原生 merge 逐值对照 ----
use sa, clear
merge 1:1 id year using "ww.dta", keepusing(ww) keep(master match) nogen
sort id year
save check, replace
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", keepusing(ww) join(LEFT) nogen
cf _all using check

* ---- 3 FULL JOIN + keepcase：键取两边非缺失的值 ----
* 3a 只写 keepcase：主表变量 sa、lev 都保留，不带入 ww
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", ///
    join(FULL) nogen ///
    keepcase(a.id b.id id | a.year b.year year)
list, sepby(id)
ds
assert "`r(varlist)'" == "id year sa lev"
assert _N == 6

* 3b 加上 keepusing(ww)：再带入 ww
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", ///
    join(FULL) nogen ///
    keepcase(a.id b.id id | a.year b.year year) ///
    keepusing(ww)
list, sepby(id)
ds
assert "`r(varlist)'" == "id year sa lev ww"
assert id == 4 & year == 2020 in 6

* 3c 写了 a. 列：主表只留点名的 sa
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", ///
    join(FULL) nogen ///
    keepcase(a.id b.id id | a.year b.year year) ///
    keepusing(a.sa b.ww)
list, sepby(id)
ds
assert "`r(varlist)'" == "id year sa ww"

* ---- 4 同名变量：using 端的 lev 自动改名 lev_1，主表的 lev 不变 ----
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", keepusing(ww lev) join(INNER) nogen
describe
list
confirm variable lev lev_1
assert _N == 3

* ---- 5 跨期匹配：取上一年的 ww ----
use sa, clear
pmerge "a.id=b.id AND b.year=a.year-1" using "ww.dta", keepusing(ww) join(LEFT) nogen
rename ww L_ww
list, sepby(id)
assert !mi(L_ww) if id == 1 & year == 2020
qui count if !mi(L_ww)
assert r(N) == 1

* ---- 6 区间匹配：按日期找当时有效的 permno ----
clear
input str6 gvkey link_s link_e permno
"001000" 18000 18999 10001
"001000" 19000 .     10002
"002000" 18500 .     20001
end
format link_s link_e %td
save link, replace

clear
input str6 gvkey datadate
"001000" 18500
"001000" 19500
"002000" 18000
"002000" 19000
end
format datadate %td
pmerge "a.gvkey=b.gvkey AND a.datadate>=b.link_s AND (a.datadate<=b.link_e OR b.link_e IS NULL)" ///
    using "link.dta", ///
    keepusing(permno) join(LEFT) nogen unique(using) verbose
list, sepby(gvkey)
assert permno[1] == 10001 & permno[2] == 10002 & mi(permno[3]) & permno[4] == 20001

* ---- 7 就近匹配：取当日或之前最近的一条评级 ----
clear
input id rdate rating
1 100 5
1 200 6
2 150 8
end
save rating, replace

clear
input id date
1 90
1 199
1 200
2 400
end
pmerge "a.id=b.id AND a.date>=b.rdate" using "rating.dta", ///
    keepusing(rdate rating) join(ASOF LEFT) nogen
list, sepby(id)
assert mi(rating[1]) & rating[2] == 5 & rating[3] == 6 & rating[4] == 8

* ---- 8 where()：连接后再筛选 ----
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", ///
    keepusing(ww) join(LEFT) nogen where(a.year >= 2020 AND a.lev < 0.5)
list
assert _N == 2

* ---- 9 CROSS JOIN：每家公司配每个年份 ----
clear
input year
2018
2019
2020
end
save years, replace
use sa, clear
keep id
duplicates drop
pmerge using "years.dta", keepusing(year) join(CROSS) nogen
list, sepby(id)
assert _N == 9

* ---- 10 其他格式：parquet、csv 与 dta 结果相同 ----
foreach f in parquet csv {
    use sa, clear
    pmerge "a.id=b.id AND a.year=b.year" using "ww.`f'", keepusing(ww) join(LEFT) nogen
    cf id year sa lev using check
    assert reldif(ww, -.9) < 1e-6 in 1
}

* ---- 11 通配符与区间 ----
use sa, clear
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", keepusing(w*) join(LEFT) nogen
ds
assert "`r(varlist)'" == "id year sa lev ww"

* ---- 12 unique(using)：匹配会造成重复行时报错，数据不变（这里应当报错）----
use sa, clear
cap noi pmerge "a.id=b.id" using "ww.dta", keepusing(ww) join(LEFT) nogen unique(using)
assert _rc == 459
cf _all using sa

* ---- 13 已有 _merge 时报错，数据不变（这里应当报错）----
use sa, clear
gen _merge = 1
cap noi pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", keepusing(ww) join(LEFT)
assert _rc == 110
pmerge "a.id=b.id AND a.year=b.year" using "ww.dta", keepusing(ww) join(LEFT) generate(m_ww)
tab m_ww

di as res _n "ALL DEMOS PASSED"
