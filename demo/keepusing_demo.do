* keepusing() 与列名还原回归测试（0.1.4）
* 1. keepusing() 不引用任何 a. 列时，master 变量全部保留，和原生 merge 一致。
*    0.1.4 之前 keepusing(x1 x2) 只输出 x1 x2，master 变量全部丢失。
* 2. pq use 读回时会把 do、end、local 改成 _do、_end、_local，
*    pmerge 要按原名还给 Stata。

clear all
discard
cd "`c(pwd)'"

clear
set obs 4
gen id  = _n
gen lev = _n*10
gen do  = _n*2
gen end = _n*3
label var do "discontinued operations"
save "ku_master.dta", replace

clear
set obs 3
gen id    = _n
gen roa   = _n/10
gen lev   = _n*7
gen local = _n*5
save "ku_using.dta", replace


di as txt _n "== 1. keepusing() 只列 using 变量：master 全部保留 =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(roa) nogen join(LEFT)
confirm variable id lev do end roa
qui count
assert r(N) == 4
assert roa == float(id/10) if id <= 3
assert mi(roa) if id == 4
di as res "PASS"

di as txt _n "== 2. 带 b. 前缀同样保留 master =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(b.roa) nogen join(LEFT)
confirm variable id lev do end roa
di as res "PASS"

di as txt _n "== 3. 显式写 a. 时只取所列的列 =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(a.id b.roa) nogen join(LEFT)
qui ds
assert "`r(varlist)'" == "id roa"
di as res "PASS"

di as txt _n "== 4. 只在 master 里的变量写进 keepusing() 也不重复输出 =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(end roa) nogen join(LEFT)
cap confirm variable end_1
assert _rc
confirm variable id lev do end roa
di as res "PASS"

di as txt _n "== 5. 两边同名：master 原名，using 加 _1 =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(lev) nogen join(LEFT)
assert lev == id*10
assert lev_1 == id*7 if id <= 3
di as res "PASS"

di as txt _n "== 6. do、end、local 保持原名，数值与标签不变 =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(local) nogen join(LEFT)
confirm variable do end local
cap confirm variable _do
assert _rc
assert do == id*2
assert end == id*3
assert local == id*5 if id <= 3
assert "`: variable label do'" == "discontinued operations"
di as res "PASS"

di as txt _n "== 7. keepusing(*) 同样还原关键字列名 =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(*) nogen join(LEFT)
confirm variable do end local lev lev_1
di as res "PASS"

di as txt _n "== 8. 生成 _merge 时也保留 master =="
use "ku_master.dta", clear
pmerge "a.id=b.id" using "ku_using.dta", keepusing(roa)
confirm variable id lev do end roa _merge
qui count if _merge == 3
assert r(N) == 3
di as res "PASS"

pmerge, clear
di as res _n "ALL KEEPUSING / NAME TESTS PASSED"
