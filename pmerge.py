"""pmerge 的 Python 端，由 pmerge.ado 分两次调用。

plan  解析 on/keepusing/keepcase/where，告诉 ado 该导出哪些列、结果由哪些列组成；
run   在 DuckDB 里只用条件列和行号做连接，写出「主表行号–using 行号」对照表。

数据本身不经过 DuckDB：主表留在 Stata 内存里，using 的列由 ado 按行号搬过来，
因此存储类型、扩展缺失值、标签和行顺序都不会因为中转而改变。
using 是 .parquet 时例外，所需的列由 DuckDB 直接读出，不必整表载入 Stata。
"""
import json
import re
import sys
from collections import Counter

import duckdb
from sfi import Data, Macro, Missing, SFIToolkit, ValueLabel


class PmergeError(Exception):
    def __init__(self, msg, rc=198):
        super().__init__(msg)
        self.rc = rc


JOINS = {"LEFT", "RIGHT", "INNER", "FULL", "CROSS", "ASOF", "ASOF LEFT"}

# a.var / b.var / a."var"。\w 覆盖 Unicode，中文及中英混合变量名都能整体匹配
_REF_PAT = r'(?<![\w."])([abAB])\.(?:"((?:[^"]|"")+)"|([^\W\d]\w*))'
_REF = re.compile(_REF_PAT)
_STR = re.compile(r"('(?:[^']|'')*')")
_WORD = re.compile(r"[^\W\d]\w*")
_CMP = re.compile(_REF_PAT + r"\s*(?:=|==|<>|!=|<=|>=|<|>)\s*" + _REF_PAT)

_NUM = re.compile(r"(U?(TINY|SMALL|BIG|HUGE)?INT(EGER)?|FLOAT|DOUBLE|DECIMAL.*)$")

_RESERVED = set(
    "_all _b byte _coef _cons double float if in int long _n _N _pi _pred _rc "
    "_skip str strL using with".split()
)

# 读进 Stata 会变成全缺失的 parquet 类型
_UNSUPPORTED = {"STRUCT", "MAP", "UNION", "BLOB", "BIT", "INTERVAL"}
# 能存但 pq 读不对的类型（DECIMAL 会静默变成全缺失），由 DuckDB 先转换
_CAST = {"DECIMAL": "DOUBLE", "HUGEINT": "DOUBLE", "UHUGEINT": "DOUBLE",
         "UBIGINT": "DOUBLE", "UUID": "VARCHAR", "ENUM": "VARCHAR"}

SIDE_NAME = {"a": "master", "b": "using"}


def q(name):
    return '"' + name.replace('"', '""') + '"'


def lit(text):
    return "'" + text.replace("'", "''") + "'"


def get(name):
    return Macro.getLocal(name)


def split_sql(expr):
    """[(文本, 是否字符串字面量)]：字面量里的 a.xxx 不是列引用"""
    return [(seg, i % 2 == 1) for i, seg in enumerate(_STR.split(expr or ""))]


def ref_name(quoted, plain):
    return quoted.replace('""', '"') if quoted else plain


def parquet_columns(con, path):
    """parquet 顶层列的真实列名（按顺序）。

    DuckDB 标识符不区分大小写，DESCRIBE 会把 lev/LEV 改成 lev/LEV_1，
    a.LEV 还会静默取到 a.lev，所以要从文件元数据里读原始列名。
    """
    rows = con.execute(
        "SELECT file_name, name, num_children FROM parquet_schema(?)", [path]
    ).fetchall()
    first = rows[0][0]
    rows = [r for r in rows if r[0] == first]
    names, i = [], 1

    def skip(i):
        n = rows[i][2] or 0
        i += 1
        for _ in range(n):
            i = skip(i)
        return i

    while i < len(rows):
        names.append(rows[i][1])
        i = skip(i)
    # 分区目录（hive）带出来的列不在文件元数据里，排在最后
    desc = con.execute("DESCRIBE SELECT * FROM read_parquet(?)", [path]).fetchall()
    return names + [r[0] for r in desc[len(names):]]


class Plan:
    def __init__(self, con):
        self.direct = get("pm_direct") == "1"
        self.sql_on = get("sql_on").strip()
        self.where = get("where_clause").strip()
        self.merge_var = get("merge_var").strip()
        self.join = self.parse_join(get("jointype"))
        self.cols = {
            "a": get("pm_a_vars").split(),
            "b": parquet_columns(con, get("using_pq")) if self.direct
            else get("pm_b_vars").split(),
        }
        self.parse_keepcase(get("keepcase_vars"))
        self.parse_keepusing(get("keepusing_vars"))
        self.name_outputs()
        self.collect_refs()
        self.check_direct(con)

    def check_direct(self, con):
        """直接读 parquet 时看一眼列类型：Stata 存不下的先报错；含日期键时主表也保留日期"""
        self.period = 1  # 主表 %tm、%ty 等按数值导出
        if not self.direct:
            return
        types = [r[1] for r in con.execute(
            "DESCRIBE SELECT * FROM read_parquet(?)", [get("using_pq")]
        ).fetchall()]
        for i in self.using_sources():
            t = types[i]
            if t.endswith("]") or t.split("(")[0] in _UNSUPPORTED:
                raise PmergeError(
                    "b.{} has type {}, which Stata cannot hold; leave it out of keepusing()"
                    .format(self.cols["b"][i], t.split("(")[0]), 109
                )
        # pq 写的 parquet 把 %tm 等也存成 DATE，此时主表同样按 DATE 导出才对得上
        if any(types[i] == "DATE" for i in self.refs["b"]):
            self.period = 0

    def parse_join(self, text):
        join = " ".join(w for w in text.upper().split() if w != "OUTER")
        if join not in JOINS:
            raise PmergeError(
                "jointype({}) is not one of LEFT, RIGHT, INNER, FULL, CROSS, "
                "ASOF or ASOF LEFT".format(text)
            )
        if join == "CROSS" and self.sql_on:
            raise PmergeError(
                "a CROSS join takes no ON condition; omit it, or use where()"
            )
        if join != "CROSS" and not self.sql_on:
            raise PmergeError("an ON condition is required")
        return join

    # ── 列定位 ───────────────────────────────────────────────────────────
    def find(self, side, name):
        """先精确匹配（Stata 语义），再退回唯一的忽略大小写匹配"""
        cols = self.cols[side]
        if name in cols:
            return cols.index(name)
        hits = [i for i, c in enumerate(cols) if c.lower() == name.lower()]
        if len(hits) > 1:
            raise PmergeError(
                "{}.{} is ambiguous: {} data has {} -- spell it exactly".format(
                    side, name, SIDE_NAME[side], " and ".join(cols[i] for i in hits)
                )
            )
        return hits[0] if hits else None

    def need(self, side, name):
        i = self.find(side, name)
        if i is None:
            raise PmergeError(
                "variable {} not found in {} data".format(name, SIDE_NAME[side]), 111
            )
        return i

    def select(self, side, pat):
        """单个变量、通配符（* ?）或区间（x1-x5）-> 列下标"""
        i = self.find(side, pat)
        if i is not None:
            return [i]
        cols = self.cols[side]
        if "*" in pat or "?" in pat:
            rx = re.compile(
                "".join({"*": ".*", "?": "."}.get(c, re.escape(c)) for c in pat)
            )
            hits = [i for i, c in enumerate(cols) if rx.fullmatch(c)]
            if not hits and pat != "*":
                raise PmergeError(
                    "no variable in {} data matches {}".format(SIDE_NAME[side], pat), 111
                )
            return hits
        if "-" in pat:
            lo, hi = pat.split("-", 1)
            if hi[:2].lower() == side + ".":
                hi = hi[2:]
            lo, hi = self.need(side, lo), self.need(side, hi)
            if lo > hi:
                raise PmergeError("{} is not in dataset order".format(pat))
            return list(range(lo, hi + 1))
        return [self.need(side, pat)]

    # ── 选项解析 ─────────────────────────────────────────────────────────
    def parse_keepcase(self, text):
        self.groups = []  # [(side1, idx1, side2, idx2, alias)]
        if not text.strip():
            return
        for group in text.split("|"):
            parts = group.split()
            if len(parts) not in (2, 3):
                raise PmergeError(
                    "keepcase(): '{}' must be 'a.var b.var' or 'a.var b.var newname'"
                    .format(group.strip())
                )
            src = []
            for p in parts[:2]:
                m = _REF.fullmatch(p)
                if not m:
                    raise PmergeError(
                        "keepcase(): '{}' must be written as a.var or b.var".format(p)
                    )
                side = m.group(1).lower()
                src.append((side, self.need(side, ref_name(m.group(2), m.group(3)))))
            alias = parts[2] if len(parts) == 3 else self.cols[src[0][0]][src[0][1]]
            self.groups.append((*src[0], *src[1], alias))
        dup = [k for k, n in Counter(g[4] for g in self.groups).items() if n > 1]
        if dup:
            raise PmergeError("keepcase(): name {} used twice".format(dup[0]))

    def parse_keepusing(self, text):
        """得到 self.items：[(side, idx, 是否来自 *)]，不含 keepcase 列"""
        merged = {}  # 已并入 keepcase 同名结果的来源列，不再单独输出
        for s1, i1, s2, i2, alias in self.groups:
            for s, i in ((s1, i1), (s2, i2)):
                if self.cols[s][i] == alias:
                    merged[(s, i)] = True
        aliases = {g[4] for g in self.groups}

        tokens = re.sub(r"\s*-\s*", "-", text).split()
        # 没有引用任何 a. 列时 master 全部保留，与原生 merge 一致
        keep_master = not any(t[:2].lower() == "a." for t in tokens)
        picked = []
        if keep_master:
            picked += [("a", i, True) for i in range(len(self.cols["a"]))]
        for t in tokens:
            if t == "*":
                picked += [("a", i, True) for i in range(len(self.cols["a"]))]
                picked += [("b", i, True) for i in range(len(self.cols["b"]))]
                continue
            if t[1:2] == "." and t[0].lower() in "ab":
                side, pat = t[0].lower(), t[2:]
            elif "." in t:
                raise PmergeError(
                    "keepusing(): unknown table prefix in '{}' (only a. and b.)".format(t)
                )
            else:
                side, pat = "b", t
                plain = not re.search(r"[*?-]", t)
                if plain and self.find("b", t) is None and self.find("a", t) is not None:
                    side = "a"
            picked += [(side, i, pat == "*") for i in self.select(side, pat)]

        self.items, seen = [], set()
        for side, i, star in picked:
            if (side, i) in seen or (side, i) in merged:
                continue
            if side == "a" and self.cols["a"][i] in aliases:
                raise PmergeError(
                    "keepcase(): {} already exists in master data; choose another name"
                    .format(self.cols["a"][i]), 110
                )
            seen.add((side, i))
            self.items.append((side, i, star))

    # ── 输出列命名 ───────────────────────────────────────────────────────
    def name_outputs(self):
        used, self.notes = set(), []
        names = {}

        def legal(name):
            new = re.sub(r"\W", "_", name)[:32] or "_"
            if new[0].isdigit() or new in _RESERVED or re.fullmatch(r"str\d+", new):
                new = ("_" + new)[:32]
            return new

        def claim(key, want):
            base, k = legal(want), 0
            name = base
            while name in used:
                k += 1
                tail = "_{}".format(k)
                name = base[: 32 - len(tail)] + tail  # Stata 变量名最长 32 个字符
            used.add(name)
            names[key] = name

        for k, g in enumerate(self.groups):
            if legal(g[4]) != g[4]:
                raise PmergeError("keepcase(): {} is not a valid name".format(g[4]))
            claim(("k", k), g[4])
        # master 先占名，同名时改的总是 using 端，与 keepusing() 里的书写顺序无关
        for side in "ab":
            for s, i, star in self.items:
                if s != side:
                    continue
                c = self.cols[s][i]
                want = c
                # b.* 展开时，凡 master 有同名列（即使没保留）一律加 _1
                if side == "b" and star and c in self.cols["a"]:
                    want = legal(c)[:30] + "_1"
                claim((s, i), want)
                if names[(s, i)] != c:
                    self.notes.append(
                        "{}.{} -> {}".format(s, c, names[(s, i)])
                    )
        if self.merge_var and self.merge_var in used:
            raise PmergeError(
                "variable {} already defined; drop it, or use generate() or nogenerate"
                .format(self.merge_var), 110
            )
        self.names = names

    # ── 条件里用到的列 ───────────────────────────────────────────────────
    def collect_refs(self):
        need = {"a": set(), "b": set()}
        for expr in (self.sql_on, self.where):
            for seg, is_str in split_sql(expr):
                if is_str:
                    continue
                for m in _REF.finditer(seg):
                    side = m.group(1).lower()
                    need[side].add(self.need(side, ref_name(m.group(2), m.group(3))))
                # 不带前缀的列名也允许：凡能对上某一侧列名的词都带上，歧义交给 DuckDB 报
                words = {w.lower() for w in _WORD.findall(_REF.sub(" ", seg))}
                for side in "ab":
                    for i, c in enumerate(self.cols[side]):
                        if c.lower() in words:
                            need[side].add(i)
        self.refs = {s: sorted(v) for s, v in need.items()}

    # ── 交给 ado 的结果 ──────────────────────────────────────────────────
    def using_sources(self):
        """需要从 using 取数的列下标（输出列 + keepcase 来源列）"""
        idx = [i for s, i, _ in self.items if s == "b"]
        for s1, i1, s2, i2, _ in self.groups:
            idx += [i for s, i in ((s1, i1), (s2, i2)) if s == "b"]
        return list(dict.fromkeys(idx))

    def export(self, con):
        a, b = self.cols["a"], self.cols["b"]
        src = self.using_sources()

        def handle(i):
            """using 列在来源 frame 里的变量名"""
            return "c{}".format(src.index(i) + 1) if self.direct else b[i]

        put = Macro.setLocal
        put("pm_join", self.join)
        put("pm_notes", ", ".join(self.notes))
        put("pm_a_refs", " ".join(a[i] for i in self.refs["a"]))
        put("pm_b_src", " ".join(handle(i) for i in src))
        if not self.direct:
            put("pm_b_refs", " ".join(b[i] for i in self.refs["b"]))
            put("pm_b_load", " ".join(b[i] for i in sorted(set(src) | set(self.refs["b"]))))

        out = [("k", str(k + 1), self.names[("k", k)]) for k in range(len(self.groups))]
        for s, i, _ in self.items:
            out.append((s, a[i] if s == "a" else handle(i), self.names[(s, i)]))
        put("pm_period", str(self.period))
        put("pm_labels", self.labels(con, src) if self.direct else "")
        put("pm_nk", str(len(self.groups)))
        put("pm_o_kind", " ".join(o[0] for o in out))
        put("pm_o_src", " ".join(o[1] for o in out))
        put("pm_o_name", " ".join(o[2] for o in out))
        for k, (s1, i1, s2, i2, _) in enumerate(self.groups, 1):
            put("pm_k{}".format(k), " ".join(
                [s1, a[i1] if s1 == "a" else handle(i1),
                 s2, a[i2] if s2 == "a" else handle(i2)]
            ))

    def labels(self, con, src):
        """pq save, statametadata 存在文件尾部的标签和格式，只取要搬的列"""
        row = con.execute(
            "SELECT decode(value) FROM parquet_kv_metadata(?) WHERE decode(key) = ? LIMIT 1",
            [get("using_pq"), "org.stata.pq.labels.v1"],
        ).fetchone()
        if not row:
            return ""
        meta = json.loads(row[0])
        cols = {}
        for k, i in enumerate(src, 1):
            info = meta.get("variables", {}).get(self.cols["b"][i])
            if info:
                cols["c{}".format(k)] = info
        used = {v.get("value_label") for v in cols.values()}
        vls = {k: v for k, v in meta.get("value_labels", {}).items() if k in used}
        # 宏里的引号和反引号会被 Stata 解释，转成十六进制再传
        return json.dumps({"cols": cols, "vls": vls}).encode().hex()

    # ── 连接 ─────────────────────────────────────────────────────────────
    def run(self, con):
        paths = {"a": get("master_pq"), "b": get("using_pq")}
        # 文件里实际有哪些列：导出的只有条件列；直接读的 parquet 是全部列
        in_file = {
            "a": self.refs["a"],
            "b": list(range(len(self.cols["b"]))) if self.direct else self.refs["b"],
        }
        handles, types, source = {}, {}, {}
        for s in "ab":
            cols = [self.cols[s][i] for i in in_file[s]]
            cnt = Counter(c.lower() for c in cols)
            # 仅大小写不同的列换成内部句柄，其余保留原名，不带前缀的写法才照常可用
            hs = [
                "__pm_{}{}".format(s, i) if cnt[c.lower()] > 1 else c
                for i, c in zip(in_file[s], cols)
            ]
            handles[s] = dict(zip(in_file[s], hs))
            path = lit(paths[s])
            desc = con.execute(
                "DESCRIBE SELECT * FROM read_parquet({})".format(path)
            ).fetchall()
            types[s] = {i: desc[k][1] for k, i in enumerate(in_file[s])}
            alias = ", ".join(q(h) for h in hs + ["__pm_row"])
            if s == "b" and self.direct:
                if re.search(r"[*?\[]", paths[s]):
                    rel = "(SELECT *, row_number() OVER () FROM read_parquet({}))"
                else:
                    rel = "(SELECT *, file_row_number + 1 FROM (SELECT * FROM " \
                          "read_parquet({}, file_row_number = true)))"
                    alias = ", ".join(q(h) for h in hs + ["__pm_frn", "__pm_row"])
                rel = rel.format(path)
            else:
                rel = "read_parquet({})".format(path)  # 行号由 ado 写在最后一列
            source[s] = "{} AS {}({})".format(rel, s, alias)

        def sub(m):
            s = m.group(1).lower()
            i = self.need(s, ref_name(m.group(2), m.group(3)))
            return "{}.{}".format(s, q(handles[s][i]))

        def days(m):
            """日期列直接与数值列比较：日期换成 Stata 的天数，与原生 merge 一致"""
            g = m.groups()
            pair = [(s.lower(), self.need(s.lower(), ref_name(qd, pl)))
                    for s, qd, pl in (g[:3], g[3:])]
            t = [types[s][i] for s, i in pair]
            if not (t.count("DATE") == 1 and any(_NUM.match(x) for x in t)):
                return m.group(0)
            k = t.index("DATE")
            whole, off = m.group(0), m.start()
            lo, hi = (m.start(1), m.end(3) if g[2] else m.end(2) + 1) if k == 0 \
                else (m.start(4), m.end())
            return "{}({} - DATE '1960-01-01'){}".format(
                whole[:lo - off], whole[lo - off:hi - off], whole[hi - off:]
            )

        def rewrite(expr):
            return "".join(
                seg if is_str else _REF.sub(sub, _CMP.sub(days, seg))
                for seg, is_str in split_sql(expr)
            )

        self.check_types(types)

        select = ["a.__pm_row::DOUBLE AS ra", "b.__pm_row::DOUBLE AS rb"]
        if self.direct:
            for k, i in enumerate(self.using_sources(), 1):
                col = "b." + q(handles["b"][i])
                to = _CAST.get(types["b"][i].split("(")[0])
                select.append("{} AS c{}".format(
                    "CAST({} AS {})".format(col, to) if to else col, k
                ))
        out = lit(get("output_pq"))
        sql = "SELECT {}\nFROM {}\n{} JOIN {}".format(
            ",\n       ".join(select), source["a"], self.join, source["b"]
        )
        if self.sql_on:
            sql += "\n  ON {}".format(rewrite(self.sql_on))
        if self.where:
            sql += "\nWHERE {}".format(rewrite(self.where))
        # DuckDB 并行连接不保证顺序：固定为主表原顺序，using 独有的行排在最后
        sql += "\nORDER BY ra NULLS LAST, rb"
        Macro.setLocal("pm_sql", " ".join(sql.split()))
        if get("verbose"):
            for line in sql.split("\n"):
                SFIToolkit.displayln(line)
        con.execute("COPY (\n{}\n) TO {} (FORMAT parquet)".format(sql, out))

        n, n1, n2, n3 = con.execute(
            "SELECT count(*), count(*) FILTER (rb IS NULL), "
            "count(*) FILTER (ra IS NULL), "
            "count(*) FILTER (ra IS NOT NULL AND rb IS NOT NULL) "
            "FROM read_parquet({})".format(out)
        ).fetchone()
        put = Macro.setLocal
        for k, v in zip(("pm_n", "pm_n1", "pm_n2", "pm_n3"), (n, n1, n2, n3)):
            put(k, str(v))
        for key, col in (("pm_dup_a", "ra"), ("pm_dup_b", "rb")):
            dup = con.execute(
                "SELECT count(*) FROM (SELECT 1 FROM read_parquet({}) "
                "WHERE ra IS NOT NULL AND rb IS NOT NULL GROUP BY {} "
                "HAVING count(*) > 1)".format(out, col)
            ).fetchone()[0]
            put(key, str(dup))

    def check_types(self, types):
        """字符串与数值直接比较时 DuckDB 会静默转换，'001' 和 '1' 都等于 1"""
        warn = []
        for expr in (self.sql_on, self.where):
            text = "".join("''" if is_str else seg for seg, is_str in split_sql(expr))
            for m in _CMP.finditer(text):
                g = m.groups()
                pair = []
                for s, qd, pl in (g[:3], g[3:]):
                    s = s.lower()
                    i = self.need(s, ref_name(qd, pl))
                    pair.append(("{}.{}".format(s, self.cols[s][i]), types[s][i]))
                kinds = {
                    "s" if t == "VARCHAR" else "n" if _NUM.match(t) else "o"
                    for _, t in pair
                }
                if kinds == {"s", "n"}:
                    warn.append(" and ".join(
                        "{} ({})".format(n, "string" if t == "VARCHAR" else "numeric")
                        for n, t in pair
                    ))
        Macro.setLocal("pm_type_warn", "; ".join(dict.fromkeys(warn)))


def apply_labels():
    """在当前 frame（刚读回的 parquet 列）上补标签和格式"""
    if not get("pm_labels"):
        return
    meta = json.loads(bytes.fromhex(get("pm_labels")).decode())
    for name, pairs in meta["vls"].items():
        ValueLabel.createLabel(name)
        for val, text in pairs.items():
            num = Missing.getValue(val) if val.startswith(".") else float(val)
            ValueLabel.setLabelValue(name, num, text)
    for col, info in meta["cols"].items():
        is_str = Data.isVarTypeStr(col) or Data.isVarTypeStrL(col)
        if info.get("label"):
            Data.setVarLabel(col, info["label"])
        fmt = info.get("format", "")
        if fmt and fmt.endswith("s") == is_str:
            Data.setVarFormat(col, fmt)
        if not is_str and info.get("value_label") in meta["vls"]:
            ValueLabel.setVarValueLabel(col, info["value_label"])


def pin_plugin():
    """让 Windows 不卸载 pq.plugin。

    clear all、discard 会卸载插件，而 pq 的后台线程此时可能没退净，Stata 会偶发卡死。
    固定后只是 DLL 留在内存里，不影响 pq 重新加载。
    """
    if sys.platform != "win32":
        return
    import ctypes
    from ctypes import wintypes

    handle = wintypes.HMODULE()
    ctypes.windll.kernel32.GetModuleHandleExW(1, "pq.plugin", ctypes.byref(handle))


def main(step):
    pin_plugin()
    if step == "labels":
        apply_labels()
        return
    Macro.setLocal("pm_error", "")
    Macro.setLocal("pm_rc", "0")
    con = duckdb.connect()
    try:
        # 内存不够时的溢出文件也放系统临时目录，不落在工作目录
        con.execute("SET temp_directory = {}".format(lit(get("pm_tmpdir"))))
        plan = Plan(con)
        if step == "plan":
            plan.export(con)
        else:
            plan.run(con)
    except PmergeError as err:
        Macro.setLocal("pm_error", str(err))
        Macro.setLocal("pm_rc", str(err.rc))
    except duckdb.Error as err:
        msg = " ".join(str(err).split("LINE ")[0].split())
        Macro.setLocal("pm_error", "DuckDB: " + msg.replace("`", "'").replace('"', ""))
        Macro.setLocal("pm_rc", "198")
    finally:
        con.close()


main(sys.argv[1])
