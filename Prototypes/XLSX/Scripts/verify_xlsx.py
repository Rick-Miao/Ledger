#!/usr/bin/env python3
"""Independent verification of the Ledger XLSX prototype output.

Run with the bundled Python (openpyxl 3.1.5, pandas 3.0.1):
    <dependencies>/python/bin/python3 Scripts/verify_xlsx.py

Checks:
  * ZIP32 structure: required parts, STORE method, UTF-8 flag bit, CRC (testzip), timestamps.
  * Every XML part parses; no <f> formula elements; no sharedStrings part.
  * openpyxl load: sheet names/order, dimensions, header style, widths, freeze pane,
    AutoFilter, number formats, warning style, data types.
  * Numeric cells are ints within ±(2^53-1); no floats; no formula cells.
  * Formula-prefixed text stays literal text (`data_type == 's'`).
  * Sample workbook four-sheet reconciliation (账单明细 / 账户资金变动 / 分币种收支汇总 / 分类汇总).
  * Edge workbook: safe boundary kept numeric, unsafe values numeric-blank + exact text + warning.
  * Empty export: four header-only sheets.
  * Second consumer path: pandas.read_excel.

Exit code 0 only when every check passes. Writes out/verification/openpyxl-report.json.
"""

from __future__ import annotations

import hashlib
import json
import platform
import sys
import zipfile
from collections import defaultdict
from pathlib import Path
import xml.etree.ElementTree as ET

from openpyxl import __version__ as openpyxl_version
from openpyxl import load_workbook
from openpyxl.utils import get_column_letter

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "out"
VERIFY_DIR = OUT / "verification"
SAFE_LIMIT = 9_007_199_254_740_991

SAMPLE = OUT / "ledger-export-sample.xlsx"
EDGE = OUT / "edge-cases.xlsx"
EMPTY = OUT / "empty-export.xlsx"

SHEET_NAMES = ["账单明细", "账户资金变动", "分币种收支汇总", "分类汇总"]

TX_HEADERS = [
    "交易ID", "发生时间(ISO 8601)", "类型", "账户ID", "账户名称", "币种",
    "金额(数值,最小单位)", "金额(精确,原币)", "目标账户ID", "目标账户名称", "目标币种",
    "目标金额(数值,最小单位)", "目标金额(精确,原币)", "分类明细", "标签",
    "商家/交易对象", "备注", "关联ID", "数值状态",
]
TX_WIDTHS = [13, 25, 10, 17, 18, 7, 21, 17, 17, 18, 9, 25, 21, 30, 24, 20, 46, 13, 24]

MV_HEADERS = [
    "交易ID", "发生时间(ISO 8601)", "交易类型", "账户ID", "账户名称", "币种",
    "资金变动(数值,最小单位)", "资金变动(精确,原币)", "方向", "业务角色", "备注", "数值状态",
]
MV_WIDTHS = [13, 25, 10, 17, 18, 7, 24, 20, 8, 30, 46, 24]

CUR_HEADERS = [
    "币种", "收入(数值,最小单位)", "收入(精确)", "支出(数值,最小单位)", "支出(精确)",
    "退款冲减(数值,最小单位)", "退款冲减(精确)", "净收支(数值,最小单位)", "净收支(精确)",
    "收支笔数", "数值状态",
]
CUR_WIDTHS = [8, 21, 15, 21, 15, 25, 17, 23, 17, 10, 24]

CAT_HEADERS = [
    "币种", "分类", "分类方向", "收入(数值,最小单位)", "收入(精确)", "支出(数值,最小单位)",
    "支出(精确)", "退款冲减(数值,最小单位)", "退款冲减(精确)", "净收支(数值,最小单位)",
    "净收支(精确)", "明细笔数", "数值状态",
]
CAT_WIDTHS = [8, 16, 10, 21, 15, 21, 15, 25, 17, 23, 17, 10, 24]

HEADER_FILL = "FF1F4E5F"
HEADER_FONT = "FFFFFFFF"
WARNING_FILL = "FFFFF2CC"
WARNING_FONT = "FF9C0006"
OK_STATUS = "正常"
OVERFLOW_STATUS = "超限，仅精确文本"

NS_MAIN = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
NS_REL = "{http://schemas.openxmlformats.org/package/2006/relationships}"
NS_CT = "{http://schemas.openxmlformats.org/package/2006/content-types}"
NS_CP = "{http://schemas.openxmlformats.org/package/2006/metadata/core-properties}"
NS_DC = "{http://purl.org/dc/elements/1.1/}"


class Checks:
    def __init__(self) -> None:
        self.passed = 0
        self.failures: list[str] = []

    def check(self, condition: bool, message: str) -> None:
        if condition:
            self.passed += 1
        else:
            self.failures.append(message)
            print(f"FAIL  {message}")

    def eq(self, actual, expected, message: str) -> None:
        self.check(actual == expected, f"{message}: expected {expected!r}, got {actual!r}")


def expected_parts(sheet_count: int) -> list[str]:
    return [
        "[Content_Types].xml",
        "_rels/.rels",
        "docProps/core.xml",
        "docProps/app.xml",
        "xl/workbook.xml",
        "xl/_rels/workbook.xml.rels",
        "xl/styles.xml",
    ] + [f"xl/worksheets/sheet{index}.xml" for index in range(1, sheet_count + 1)]


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    digest.update(path.read_bytes())
    return digest.hexdigest()


def check_package(c: Checks, path: Path, tab_names: list[str], title_fragment: str) -> None:
    label = path.name
    with zipfile.ZipFile(path) as archive:
        c.eq(archive.testzip(), None, f"{label}: CRC check via zipfile.testzip()")
        names = archive.namelist()
        c.eq(names, expected_parts(len(tab_names)), f"{label}: ZIP entry list (7 package parts + one per sheet)")
        for info in archive.infolist():
            c.eq(info.compress_type, zipfile.ZIP_STORED, f"{label}: {info.filename} stored (method 0)")
            c.check(bool(info.flag_bits & 0x800), f"{label}: {info.filename} general-purpose UTF-8 flag bit 11 set")
            c.check(not (info.flag_bits & 0x1), f"{label}: {info.filename} not encrypted")
            c.check(info.file_size == len(archive.read(info.filename)), f"{label}: {info.filename} size matches payload")
            c.eq(info.date_time[0], 2026, f"{label}: {info.filename} DOS timestamp uses fixture year 2026")

        # No deflate, no data descriptor: local header fields equal central directory fields.
        c.eq(archive.getinfo("xl/workbook.xml").compress_size,
             archive.getinfo("xl/workbook.xml").file_size,
             f"{label}: xl/workbook.xml compressed size == uncompressed size (STORE)")

        # Every XML part is well-formed. (xmllint is run separately by run_all.sh.)
        xml_roots = {}
        for name in names:
            if name.endswith(".xml") or name.endswith(".rels"):
                xml_roots[name] = ET.fromstring(archive.read(name))
        c.eq(len(xml_roots), len(names), f"{label}: every ZIP entry is parsed XML")

        # Required parts / relationships.
        c.check("[Content_Types].xml" in names and "xl/styles.xml" in names, f"{label}: content types + styles present")
        c.check("xl/sharedStrings.xml" not in names, f"{label}: no sharedStrings part (inline strings only)")
        workbook = xml_roots["xl/workbook.xml"]
        sheet_nodes = workbook.findall(f"{NS_MAIN}sheets/{NS_MAIN}sheet")
        c.eq([node.get("name") for node in sheet_nodes], tab_names, f"{label}: workbook sheet names & order")
        c.eq([node.get("sheetId") for node in sheet_nodes], [str(i + 1) for i in range(len(tab_names))],
             f"{label}: sheetId sequence")
        c.eq([node.get("{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id") for node in sheet_nodes],
             [f"rId{i + 1}" for i in range(len(tab_names))], f"{label}: sheet relationship ids")

        workbook_rels = {
            rel.get("Id"): rel
            for rel in xml_roots["xl/_rels/workbook.xml.rels"].findall(f"{NS_REL}Relationship")
        }
        for index in range(1, len(tab_names) + 1):
            rel = workbook_rels.get(f"rId{index}")
            c.check(rel is not None and rel.get("Target") == f"worksheets/sheet{index}.xml",
                    f"{label}: workbook rel rId{index} -> worksheets/sheet{index}.xml")
            c.check(f"xl/worksheets/sheet{index}.xml" in names, f"{label}: sheet{index}.xml exists")
        style_rel = workbook_rels.get(f"rId{len(tab_names) + 1}")
        c.check(style_rel is not None and style_rel.get("Target") == "styles.xml", f"{label}: workbook rel -> styles.xml")

        root_rels = {
            rel.get("Id"): rel
            for rel in xml_roots["_rels/.rels"].findall(f"{NS_REL}Relationship")
        }
        targets = {rel.get("Target") for rel in root_rels.values()}
        c.check({"xl/workbook.xml", "docProps/core.xml", "docProps/app.xml"} <= targets,
                f"{label}: root rels target workbook, core props, app props")

        content_types = xml_roots["[Content_Types].xml"]
        overrides = {node.get("PartName") for node in content_types.findall(f"{NS_CT}Override")}
        required_overrides = {
            "/xl/workbook.xml", "/xl/styles.xml", "/docProps/core.xml", "/docProps/app.xml",
        } | {f"/xl/worksheets/sheet{index}.xml" for index in range(1, len(tab_names) + 1)}
        c.check(required_overrides <= overrides, f"{label}: [Content_Types].xml overrides cover all parts")
        defaults = {node.get("Extension"): node.get("ContentType") for node in content_types.findall(f"{NS_CT}Default")}
        c.check("rels" in defaults and "xml" in defaults, f"{label}: content type defaults for rels/xml")

        # No formula elements, no shared-string cells, anywhere.
        for name, root in xml_roots.items():
            formula_nodes = [node for node in root.iter() if node.tag == f"{NS_MAIN}f"]
            c.eq(len(formula_nodes), 0, f"{label}: {name} has no <f> formula elements")
            shared_nodes = [node for node in root.iter() if node.tag == f"{NS_MAIN}c" and node.get("t") == "s"]
            c.eq(len(shared_nodes), 0, f"{label}: {name} has no shared-string cells")
            c.check(b"<f>" not in archive.read(name) and b"<f " not in archive.read(name),
                    f"{label}: {name} raw bytes contain no formula element")
        for index in range(1, len(tab_names) + 1):
            sheet_root = xml_roots[f"xl/worksheets/sheet{index}.xml"]
            c.eq(sheet_root.tag, f"{NS_MAIN}worksheet", f"{label}: sheet{index}.xml root is worksheet")
            c.check(sheet_root.find(f"{NS_MAIN}sheetData") is not None, f"{label}: sheet{index}.xml has sheetData")

        # Styles: six cellXfs, one custom signed-integer numFmt (164), header + warning fills.
        styles = xml_roots["xl/styles.xml"]
        cell_xfs = styles.find(f"{NS_MAIN}cellXfs")
        c.eq(cell_xfs.get("count"), "6", f"{label}: styles cellXfs count is 6")
        c.eq(len(cell_xfs.findall(f"{NS_MAIN}xf")), 6, f"{label}: styles has 6 xf entries")
        num_fmts = {node.get("numFmtId"): node.get("formatCode") for node in styles.iter(f"{NS_MAIN}numFmt")}
        c.eq(num_fmts.get("164"), "#,##0;[Red]-#,##0", f"{label}: custom signed integer numFmt 164")
        font_fills = [node.get("rgb") for node in styles.iter() if node.tag.endswith("}fgColor")]
        c.check(HEADER_FILL in font_fills and WARNING_FILL in font_fills, f"{label}: styles define header + warning fills")

        # docProps carry the report scope and a sensitive-data notice.
        core = xml_roots["docProps/core.xml"]
        title = core.findtext(f"{NS_DC}title") or ""
        subject = core.findtext(f"{NS_DC}subject") or ""
        description = core.findtext(f"{NS_DC}description") or ""
        c.check(title_fragment in title, f"{label}: core title contains '{title_fragment}' (got {title!r})")
        c.check("导出范围与筛选" in subject, f"{label}: core subject records export scope/filters")
        c.check("敏感财务信息" in description, f"{label}: core description contains sensitive-data notice")
        c.check("9007199254740991" in description, f"{label}: core description documents the safe integer limit")
        app = xml_roots["docProps/app.xml"]
        app_titles = [node.text for node in app.iter() if node.tag.endswith("}lpstr")]
        c.check(all(name in app_titles for name in tab_names), f"{label}: app.xml TitlesOfParts lists all sheets")

        # Validate the single changed cell in the edge workbook: literal `_x000A_` is
        # escaped on disk as `_x005F_x000A_` per OOXML ST_Xstring.
        if path == EDGE:
            sheet1_bytes = archive.read("xl/worksheets/sheet1.xml")
            c.check(b"_x005F_x000A_" in sheet1_bytes, f"{label}: literal _x000A_ tag escaped per OOXML ST_Xstring")
            c.check(b"_x000A_" not in sheet1_bytes.replace(b"_x005F_x000A_", b""),
                    f"{label}: no unescaped _x000A_ control word remains on disk")
            c.check(b"\x01" not in sheet1_bytes, f"{label}: no raw XML-invalid control byte in sheet1.xml")


def get_rows(ws):
    """Return (header, list-of-dicts, list-of-cells-per-row) for a worksheet."""
    rows = list(ws.iter_rows())
    header = [cell.value for cell in rows[0]]
    dicts = [dict(zip(header, [cell.value for cell in row])) for row in rows[1:]]
    return header, dicts, rows[1:]


def check_header_and_layout(c: Checks, ws, label: str, headers, widths, max_row: int,
                            auto_filter: str | None, data_rows: int) -> None:
    c.eq([cell.value for cell in ws[1]], headers, f"{label}: header labels")
    c.eq(ws.max_row, max_row, f"{label}: max_row")
    c.eq(ws.max_column, len(headers), f"{label}: max_column")
    c.eq(ws.freeze_panes, "A2", f"{label}: header frozen (pane ySplit=1, topLeftCell=A2)")
    c.eq(ws.auto_filter.ref, auto_filter, f"{label}: AutoFilter ref")
    c.check(ws.sheet_view.showGridLines is False, f"{label}: gridlines hidden (borders instead)")
    c.eq(ws.row_dimensions[1].height, 36, f"{label}: header row height 36")
    c.eq(ws.dimensions, f"A1:{get_column_letter(len(headers))}{max_row}", f"{label}: worksheet dimension")
    for col_index, expected_width in enumerate(widths, start=1):
        letter = get_column_letter(col_index)
        actual_width = ws.column_dimensions[letter].width
        c.eq(round(actual_width, 2), expected_width, f"{label}: column {letter} width")
    for cell in ws[1]:
        c.check(cell.font.bold is True, f"{label}: {cell.coordinate} header bold")
        c.check(cell.font.color is not None and cell.font.color.rgb == HEADER_FONT,
                f"{label}: {cell.coordinate} header font colour white")
        c.check(cell.fill.fill_type == "solid" and cell.fill.fgColor.rgb == HEADER_FILL,
                f"{label}: {cell.coordinate} header fill dark teal")
        c.check(cell.alignment.horizontal == "center" and cell.alignment.vertical == "center",
                f"{label}: {cell.coordinate} header centred")
        c.check(cell.alignment.wrap_text is True, f"{label}: {cell.coordinate} header wraps")
        c.check(cell.border.left.style == "thin", f"{label}: {cell.coordinate} header has thin border")


def check_cell_types(c: Checks, wb, label: str) -> dict:
    formula_cells, float_cells, numeric_cells, text_cells = [], [], [], []
    for ws in wb.worksheets:
        for row in ws.iter_rows():
            for cell in row:
                if cell.data_type == "f":
                    formula_cells.append(f"{ws.title}!{cell.coordinate}")
                if isinstance(cell.value, bool):
                    c.check(False, f"{label}: unexpected boolean cell {ws.title}!{cell.coordinate}")
                if isinstance(cell.value, float):
                    float_cells.append(f"{ws.title}!{cell.coordinate}")
                if isinstance(cell.value, int) and not isinstance(cell.value, bool):
                    numeric_cells.append((ws.title, cell.coordinate, cell.value))
                if isinstance(cell.value, str):
                    text_cells.append((ws.title, cell.coordinate, cell.value, cell.data_type))
    c.eq(formula_cells, [], f"{label}: no cell has data_type 'f' (no formulas anywhere)")
    c.eq(float_cells, [], f"{label}: no floating-point cell values (amounts are integers in minor units)")
    over = [item for item in numeric_cells if abs(item[2]) > SAFE_LIMIT]
    c.eq(over, [], f"{label}: every numeric cell is within ±(2^53-1)")
    non_int = [(ws, coord) for ws, coord, _ in numeric_cells if not isinstance(_, int)]
    c.eq(non_int, [], f"{label}: numeric cells are integers")
    wrong_text_type = [f"{ws}!{coord}" for ws, coord, _, dtype in text_cells if dtype != "s"]
    c.eq(wrong_text_type, [], f"{label}: every text cell has data_type 's'")
    max_abs = max((abs(value) for _, _, value in numeric_cells), default=0)
    return {
        "numeric_cell_count": len(numeric_cells),
        "text_cell_count": len(text_cells),
        "max_abs_numeric": max_abs,
        "formula_cells": formula_cells,
        "float_cells": float_cells,
    }


def prefix_hits(c: Checks, wb, label: str) -> list[dict]:
    """Cells whose text starts with a formula sigil / tab; all must be literal strings."""
    hits = []
    for ws in wb.worksheets:
        for row in ws.iter_rows():
            for cell in row:
                if isinstance(cell.value, str) and cell.value.startswith(("=", "+", "-", "@", "\t")):
                    hits.append({
                        "sheet": ws.title, "cell": cell.coordinate,
                        "text": cell.value if len(cell.value) <= 80 else cell.value[:77] + "...",
                        "data_type": cell.data_type,
                    })
                    c.eq(cell.data_type, "s", f"{label}: prefix-text {ws.title}!{cell.coordinate} is literal string, not formula")
    return hits


# --------------------------------------------------------------------------- sample

SAMPLE_TX = [
    # id, minor, exact, type, currency, direction-account, target-minor, target-exact, target-currency
    ("txn-0001", -1234, "-12.34", "支出", "CNY", "acc-wechat", None, None, None),
    ("txn-0002", -88800, "-888.00", "支出", "CNY", "acc-cmb-credit", None, None, None),
    ("txn-0003", 1800000, "18000.00", "收入", "CNY", "acc-cmb-debit", None, None, None),
    ("txn-0004", -50000, "-500.00", "转账", "CNY", "acc-cmb-debit", 50000, "500.00", "CNY"),
    ("txn-0005", -50000, "-500.00", "转账", "CNY", "acc-cmb-debit", 10500, "105.00", "AUD"),
    ("txn-0006", -500, "-5.00", "支出", "CNY", "acc-cmb-debit", None, None, None),
    ("txn-0007", -6000, "-60.00", "支出", "CNY", "acc-cmb-credit", None, None, None),
    ("txn-0008", 3000, "30.00", "退款", "CNY", "acc-cmb-credit", None, None, None),
    ("txn-0009", 2000, "20.00", "余额调整", "CNY", "acc-cash", None, None, None),
]

SAMPLE_NOTES = {
    "txn-0001": "+86 138-0000-0000 预订早餐；老板说“马上好”",
    "txn-0002": "买了《三体》全集，商家说“明天到货”",
    "txn-0003": "11 月工资，含补贴",
    "txn-0004": "储蓄卡转入微信零钱",
    "txn-0005": "跨币种转账：CNY 500.00 → AUD 105.00（参考汇率 0.21）",
    "txn-0006": "跨币种转账手续费",
    "txn-0007": "= 36.00 + 24.00\n超市采购（餐饮 36.00 / 日用 24.00）",
    "txn-0008": "-30.00 已退回信用卡；\"7 天无理由\"售后",
    "txn-0009": "@现金盘点：实际 20.00，校准差额 +20.00",
}

SAMPLE_CATEGORY_DETAIL = {
    "txn-0001": "餐饮 12.34",
    "txn-0002": "购物 888.00",
    "txn-0003": "工资 18000.00",
    "txn-0004": None,
    "txn-0005": None,
    "txn-0006": "手续费 5.00",
    "txn-0007": "餐饮 36.00；日用 24.00",
    "txn-0008": "购物 30.00（退款冲减）",
    "txn-0009": None,
}

SAMPLE_MOVEMENTS = [
    # transaction id, account id, currency, minor, exact, direction, role
    ("txn-0001", "acc-wechat", "CNY", -1234, "-12.34", "流出", "支出 · 餐饮"),
    ("txn-0002", "acc-cmb-credit", "CNY", -88800, "-888.00", "流出", "支出 · 购物"),
    ("txn-0003", "acc-cmb-debit", "CNY", 1800000, "18000.00", "流入", "收入 · 工资"),
    ("txn-0004", "acc-cmb-debit", "CNY", -50000, "-500.00", "流出", "转出 → 微信零钱（CNY）"),
    ("txn-0004", "acc-wechat", "CNY", 50000, "500.00", "流入", "转入 ← 招商银行储蓄卡（CNY）"),
    ("txn-0005", "acc-cmb-debit", "CNY", -50000, "-500.00", "流出", "转出 → 澳洲联邦银行（AUD）"),
    ("txn-0005", "acc-aud", "AUD", 10500, "105.00", "流入", "转入 ← 招商银行储蓄卡（CNY）"),
    ("txn-0006", "acc-cmb-debit", "CNY", -500, "-5.00", "流出", "支出 · 手续费"),
    ("txn-0007", "acc-cmb-credit", "CNY", -6000, "-60.00", "流出", "支出（拆分） · 餐饮、日用"),
    ("txn-0008", "acc-cmb-credit", "CNY", 3000, "30.00", "流入", "退款 · 购物"),
    ("txn-0009", "acc-cash", "CNY", 2000, "20.00", "流入", "余额调整"),
]

SAMPLE_CURRENCY = {
    "CNY": {
        "income_n": 1800000, "income_t": "18000.00",
        "expense_n": 96534, "expense_t": "965.34",
        "refund_n": 3000, "refund_t": "30.00",
        "net_n": 1706466, "net_t": "17064.66",
        "count": 6, "status": OK_STATUS,
    },
    "AUD": {
        "income_n": 0, "income_t": "0.00",
        "expense_n": 0, "expense_t": "0.00",
        "refund_n": 0, "refund_t": "0.00",
        "net_n": 0, "net_t": "0.00",
        "count": 0, "status": OK_STATUS,
    },
}

SAMPLE_CATEGORY = {
    # (currency, category): direction, income, expense, refund, net, entry_count, net_text
    ("CNY", "餐饮"): ("支出", 0, 4834, 0, -4834, 2, "-48.34"),
    ("CNY", "购物"): ("支出", 0, 88800, 3000, -85800, 2, "-858.00"),
    ("CNY", "日用"): ("支出", 0, 2400, 0, -2400, 1, "-24.00"),
    ("CNY", "手续费"): ("支出", 0, 500, 0, -500, 1, "-5.00"),
    ("CNY", "工资"): ("收入", 1800000, 0, 0, 1800000, 1, "18000.00"),
}

# --------------------------------------------------------------------------- edge

EDGE_TX = {
    # id: (numeric or None, exact, target numeric, target exact, status)
    "edge-0001": (9007199254740991, "90071992547409.91", None, None, OK_STATUS),
    "edge-0002": (None, "90071992547409.92", None, None, OVERFLOW_STATUS),
    "edge-0003": (None, "9223372036854775807", None, None, OVERFLOW_STATUS),
    "edge-0004": (-10123, "-10.123", None, None, OK_STATUS),
    "edge-0005": (None, "-9223372036854775.807", None, None, OVERFLOW_STATUS),
    "edge-0006": (None, "-92233720368547758.08", None, None, OVERFLOW_STATUS),
    "edge-0007": (-9007199254740991, "-90071992547409.91", None, None, OK_STATUS),
    "edge-0008": (-1, "-0.01", None, None, OK_STATUS),
}

EDGE_TEXT = {
    "edge-0001": {"备注": "=1+1", "标签": "公式前缀", "商家/交易对象": "A&B <商家> \"引号\" 'apos'"},
    "edge-0002": {"备注": "=HYPERLINK(\"http://example.invalid\",\"点我\")", "标签": "公式前缀, 超限"},
    "edge-0003": {"备注": "+SUM(A1:A2)", "标签": "=SUM(A1:A2), +SUM(A1:A2), -2+3, @SUM(A1:A2)"},
    "edge-0004": {"备注": "-2+3", "标签": "三位小数"},
    "edge-0005": {"备注": "@SUM(A1:A2)", "标签": "超限", "商家/交易对象": "  前后留白  "},
    "edge-0006": {"备注": "\t=1+1 前导制表符", "标签": "_x005F_x000A_"},
    "edge-0007": {
        "备注": "“双引号”与‘单引号’ & <tag> \"dq\" 'sq'\n第二行 🍜",
        "标签": "中文 / 引号",
        "商家/交易对象": "引号 & 换行",
    },
    "edge-0008": {
        "备注": "控制字符[\ufffd]应替换为 U+FFFD；CRLF 换行\n第二行；长文本：" + "账" * 200 + "。",
        "标签": "控制字符, 长文本",
        "商家/交易对象": "  前导与尾随空格  ",
    },
}

EDGE_CURRENCY = {
    "USD": (9007199254740991, "90071992547409.91", 1, "0.01", 0, "0.00", 9007199254740990, "90071992547409.90", 2, OK_STATUS),
    "EUR": (None, "90071992547409.92", 0, "0.00", 0, "0.00", None, "90071992547409.92", 1, OVERFLOW_STATUS),
    "JPY": (None, "9223372036854775807", 0, "0", 0, "0", None, "9223372036854775807", 1, OVERFLOW_STATUS),
    "KWD": (0, "0.000", 10123, "10.123", 0, "0.000", -10123, "-10.123", 1, OK_STATUS),
    "BHD": (0, "0.000", None, "9223372036854775.807", 0, "0.000", None, "-9223372036854775.807", 1, OVERFLOW_STATUS),
    "CHF": (0, "0.00", 0, "0.00", 0, "0.00", 0, "0.00", 0, OK_STATUS),
    "CAD": (0, "0.00", 9007199254740991, "90071992547409.91", 0, "0.00", -9007199254740991, "-90071992547409.91", 1, OK_STATUS),
}

EDGE_CATEGORY = {
    ("USD", "边界收入"): ("收入", 9007199254740991, "90071992547409.91", 0, "0.00", 0, "0.00", 9007199254740991, "90071992547409.91", 1, OK_STATUS),
    ("USD", "边界支出"): ("支出", 0, "0.00", 1, "0.01", 0, "0.00", -1, "-0.01", 1, OK_STATUS),
    ("EUR", "边界收入"): ("收入", None, "90071992547409.92", 0, "0.00", 0, "0.00", None, "90071992547409.92", 1, OVERFLOW_STATUS),
    ("JPY", "边界收入"): ("收入", None, "9223372036854775807", 0, "0", 0, "0", None, "9223372036854775807", 1, OVERFLOW_STATUS),
    ("KWD", "边界支出"): ("支出", 0, "0.000", 10123, "10.123", 0, "0.000", -10123, "-10.123", 1, OK_STATUS),
    ("BHD", "边界支出"): ("支出", 0, "0.000", None, "9223372036854775.807", 0, "0.000", None, "-9223372036854775.807", 1, OVERFLOW_STATUS),
    ("CAD", "边界支出"): ("支出", 0, "0.00", 9007199254740991, "90071992547409.91", 0, "0.00", -9007199254740991, "-90071992547409.91", 1, OK_STATUS),
}

EDGE_MOVEMENT_NUMERIC = {
    "edge-0001": (9007199254740991, "90071992547409.91"),
    "edge-0002": (None, "90071992547409.92"),
    "edge-0003": (None, "9223372036854775807"),
    "edge-0004": (-10123, "-10.123"),
    "edge-0005": (None, "-9223372036854775.807"),
    "edge-0006": (None, "-92233720368547758.08"),
    "edge-0007": (-9007199254740991, "-90071992547409.91"),
    "edge-0008": (-1, "-0.01"),
}


def verify_sample(c: Checks, report: dict) -> None:
    print("\n== ledger-export-sample.xlsx (openpyxl)")
    wb = load_workbook(SAMPLE, data_only=False)
    c.eq(wb.sheetnames, SHEET_NAMES, "sample: sheet names & order")
    c.eq(len(wb.worksheets), 4, "sample: four sheets")
    c.check("Ledger 账单导出｜2026年11月" in (wb.properties.title or ""), "sample: doc title")
    c.check("导出范围与筛选" in (wb.properties.subject or ""), "sample: doc subject carries scope/filter")
    c.check("敏感财务信息" in (wb.properties.description or ""), "sample: doc description warns sensitive data")
    c.eq(wb.properties.creator, "Ledger", "sample: doc creator")
    c.eq(wb.properties.keywords, "Ledger, 账单导出, XLSX", "sample: doc keywords")
    c.eq((wb.properties.created.year, wb.properties.created.month, wb.properties.created.day),
         (2026, 12, 21), "sample: created date from fixture")

    tx_ws, mv_ws, cur_ws, cat_ws = wb.worksheets
    check_header_and_layout(c, tx_ws, "sample/账单明细", TX_HEADERS, TX_WIDTHS, 10, "A1:S10", 9)
    check_header_and_layout(c, mv_ws, "sample/账户资金变动", MV_HEADERS, MV_WIDTHS, 12, "A1:L12", 11)
    check_header_and_layout(c, cur_ws, "sample/分币种收支汇总", CUR_HEADERS, CUR_WIDTHS, 3, "A1:K3", 2)
    check_header_and_layout(c, cat_ws, "sample/分类汇总", CAT_HEADERS, CAT_WIDTHS, 6, "A1:M6", 5)
    c.check(tx_ws.sheet_view.tabSelected is True, "sample: first sheet tab selected")
    c.check(not (mv_ws.sheet_view.tabSelected is True), "sample: non-first sheets not tab-selected")

    # Styles / number formats / alignment evidence on representative cells.
    c.eq(tx_ws["G2"].number_format, "#,##0;[Red]-#,##0", "sample: signed amount number format")
    c.eq(cur_ws["B2"].number_format, "#,##0", "sample: non-negative amount number format")
    c.eq(cur_ws["J2"].number_format, "0", "sample: count number format")
    c.check(tx_ws["Q2"].alignment.wrap_text is True, "sample: body cells wrap text")
    c.check(tx_ws["Q2"].alignment.vertical == "top", "sample: body cells top aligned")
    c.check(tx_ws["G2"].border.left.style == "thin", "sample: numeric body cells keep thin border")
    c.check(tx_ws["G2"].alignment.horizontal == "right", "sample: numeric cells right aligned")
    c.check(cat_ws["A2"].fill.fill_type in (None, "none"), "sample: body cells have no header fill")

    # 账单明细 rows.
    _, tx_rows, _ = get_rows(tx_ws)
    c.eq([row["交易ID"] for row in tx_rows], [item[0] for item in SAMPLE_TX], "sample: transaction ids in order")
    for row, (tx_id, minor, exact, kind, currency, account_id, target_minor, target_exact, target_currency) in zip(tx_rows, SAMPLE_TX):
        c.eq(row["金额(数值,最小单位)"], minor, f"sample/{tx_id}: numeric amount")
        c.check(type(row["金额(数值,最小单位)"]) is int, f"sample/{tx_id}: numeric amount is int, not float")
        c.eq(row["金额(精确,原币)"], exact, f"sample/{tx_id}: exact amount text")
        c.eq(row["类型"], kind, f"sample/{tx_id}: type")
        c.eq(row["币种"], currency, f"sample/{tx_id}: currency")
        c.eq(row["账户ID"], account_id, f"sample/{tx_id}: account id")
        c.eq(row["目标金额(数值,最小单位)"], target_minor, f"sample/{tx_id}: target numeric amount")
        c.eq(row["目标金额(精确,原币)"], target_exact, f"sample/{tx_id}: target exact amount")
        c.eq(row["目标币种"], target_currency, f"sample/{tx_id}: target currency")
        c.eq(row["备注"], SAMPLE_NOTES[tx_id], f"sample/{tx_id}: note round-trips exactly")
        c.eq(row["分类明细"], SAMPLE_CATEGORY_DETAIL[tx_id], f"sample/{tx_id}: category detail")
        c.eq(row["数值状态"], OK_STATUS, f"sample/{tx_id}: numeric status OK")
    c.eq(tx_rows[0]["发生时间(ISO 8601)"], "2026-11-01T09:05:00+08:00", "sample: occurredAt formatted in report timezone")
    c.eq(tx_rows[4]["发生时间(ISO 8601)"], "2026-11-09T08:15:00+08:00", "sample: cross-currency transfer timestamp")
    c.eq(tx_rows[3]["目标账户ID"], "acc-wechat", "sample: same-currency transfer target id")
    c.eq(tx_rows[4]["目标账户名称"], "澳洲联邦银行", "sample: cross-currency transfer target name")
    c.eq(tx_rows[5]["关联ID"], "txn-0005", "sample: fee linked to parent transfer")
    c.eq(tx_rows[7]["关联ID"], "txn-0002", "sample: refund linked to original transaction")
    c.eq(tx_rows[8]["标签"], None, "sample: empty tag list is a blank cell")
    c.eq(tx_rows[1]["商家/交易对象"], "京东自营", "sample: counterparty")
    c.check("\n" in tx_rows[6]["备注"] and "\r" not in tx_rows[6]["备注"],
            "sample: newline preserved as LF inside a note (no CR)")
    c.eq(tx_rows[0]["标签"], "日常, 早餐", "sample: tags joined with comma-space")

    # 账户资金变动 rows.
    _, mv_rows, _ = get_rows(mv_ws)
    c.eq(len(mv_rows), 11, "sample: 11 movement rows")
    for index, (row, expected) in enumerate(zip(mv_rows, SAMPLE_MOVEMENTS)):
        tx_id, account_id, currency, minor, exact, direction, role = expected
        c.eq(row["交易ID"], tx_id, f"sample/movement[{index}]: transaction id")
        c.eq(row["账户ID"], account_id, f"sample/movement[{index}]: account id")
        c.eq(row["币种"], currency, f"sample/movement[{index}]: currency")
        c.eq(row["资金变动(数值,最小单位)"], minor, f"sample/movement[{index}]: numeric change")
        c.eq(row["资金变动(精确,原币)"], exact, f"sample/movement[{index}]: exact change")
        c.eq(row["方向"], direction, f"sample/movement[{index}]: direction")
        c.eq(row["业务角色"], role, f"sample/movement[{index}]: role")
        c.eq(row["数值状态"], OK_STATUS, f"sample/movement[{index}]: status OK")
    c.eq(mv_rows[6]["账户名称"], "澳洲联邦银行", "sample: AUD target movement account")
    c.eq(mv_rows[6]["交易类型"], "转账", "sample: AUD target movement type is 转账 (not income)")

    # 分币种收支汇总 rows.
    _, cur_rows, _ = get_rows(cur_ws)
    c.eq([row["币种"] for row in cur_rows], ["CNY", "AUD"], "sample: one row per currency, no mixed-currency total row")
    cur_by_ccy = {row["币种"]: row for row in cur_rows}
    for currency, expected in SAMPLE_CURRENCY.items():
        row = cur_by_ccy[currency]
        c.eq(row["收入(数值,最小单位)"], expected["income_n"], f"sample/{currency}: income numeric")
        c.eq(row["收入(精确)"], expected["income_t"], f"sample/{currency}: income exact")
        c.eq(row["支出(数值,最小单位)"], expected["expense_n"], f"sample/{currency}: expense numeric")
        c.eq(row["支出(精确)"], expected["expense_t"], f"sample/{currency}: expense exact")
        c.eq(row["退款冲减(数值,最小单位)"], expected["refund_n"], f"sample/{currency}: refund numeric")
        c.eq(row["退款冲减(精确)"], expected["refund_t"], f"sample/{currency}: refund exact")
        c.eq(row["净收支(数值,最小单位)"], expected["net_n"], f"sample/{currency}: net numeric")
        c.eq(row["净收支(精确)"], expected["net_t"], f"sample/{currency}: net exact")
        c.eq(row["收支笔数"], expected["count"], f"sample/{currency}: transaction count")
        c.eq(row["数值状态"], expected["status"], f"sample/{currency}: status")
        c.check(type(row["净收支(数值,最小单位)"]) is int, f"sample/{currency}: net is int")
    # Refund reduces expense, transfers/adjustments excluded.
    c.eq(cur_by_ccy["CNY"]["支出(数值,最小单位)"], 1234 + 88800 + 500 + 6000, "sample: CNY expense = 12.34 + 888.00 + 5.00 + 60.00")
    c.eq(cur_by_ccy["CNY"]["净收支(数值,最小单位)"], 1800000 - 96534 + 3000, "sample: CNY net = income - expense + refund")
    c.eq(cur_by_ccy["AUD"]["收入(数值,最小单位)"], 0, "sample: AUD transfer inflow is not income")

    # 分类汇总 rows.
    _, cat_rows, _ = get_rows(cat_ws)
    c.eq([(row["币种"], row["分类"]) for row in cat_rows], list(SAMPLE_CATEGORY.keys()), "sample: category rows & order")
    for row in cat_rows:
        key = (row["币种"], row["分类"])
        direction, income_n, expense_n, refund_n, net_n, count, net_text = SAMPLE_CATEGORY[key]
        c.eq(row["分类方向"], direction, f"sample/category{key}: direction")
        c.eq(row["收入(数值,最小单位)"], income_n, f"sample/category{key}: income numeric")
        c.eq(row["支出(数值,最小单位)"], expense_n, f"sample/category{key}: expense numeric")
        c.eq(row["退款冲减(数值,最小单位)"], refund_n, f"sample/category{key}: refund numeric")
        c.eq(row["净收支(数值,最小单位)"], net_n, f"sample/category{key}: net numeric")
        c.eq(row["净收支(精确)"], net_text, f"sample/category{key}: net exact")
        c.eq(row["明细笔数"], count, f"sample/category{key}: entry count")
        c.eq(row["数值状态"], OK_STATUS, f"sample/category{key}: status")
    # Exact text columns for income/expense/refund also present (spot-check two rows).
    c.eq(cat_rows[0]["支出(精确)"], "48.34", "sample: 餐饮 expense exact 48.34")
    c.eq(cat_rows[1]["退款冲减(精确)"], "30.00", "sample: 购物 refund exact 30.00")
    c.eq(cat_rows[4]["收入(精确)"], "18000.00", "sample: 工资 income exact 18000.00")

    # ---- Cross-sheet reconciliation -------------------------------------------------
    def aggregate_transactions():
        agg = defaultdict(lambda: {"income": 0, "expense": 0, "refund": 0, "count": 0})
        for row in tx_rows:
            currency = row["币种"]
            kind = row["类型"]
            amount = row["金额(数值,最小单位)"]
            if kind == "收入":
                agg[currency]["income"] += amount
                agg[currency]["count"] += 1
            elif kind == "支出":
                agg[currency]["expense"] += -amount
                agg[currency]["count"] += 1
            elif kind == "退款":
                agg[currency]["refund"] += amount
                agg[currency]["count"] += 1
        return agg

    def aggregate_movements():
        agg = defaultdict(lambda: {"income": 0, "expense": 0, "refund": 0, "count": 0})
        for row in mv_rows:
            kind = row["交易类型"]
            if kind not in ("收入", "支出", "退款"):
                continue
            currency = row["币种"]
            amount = row["资金变动(数值,最小单位)"]
            if kind == "收入":
                agg[currency]["income"] += amount
            elif kind == "支出":
                agg[currency]["expense"] += -amount
            elif kind == "退款":
                agg[currency]["refund"] += amount
            agg[currency]["count"] += 1
        return agg

    tx_agg = aggregate_transactions()
    mv_agg = aggregate_movements()
    for currency, row in cur_by_ccy.items():
        c.eq((row["收入(数值,最小单位)"], row["支出(数值,最小单位)"], row["退款冲减(数值,最小单位)"],
              row["净收支(数值,最小单位)"], row["收支笔数"]),
             (tx_agg[currency]["income"], tx_agg[currency]["expense"], tx_agg[currency]["refund"],
              tx_agg[currency]["income"] - tx_agg[currency]["expense"] + tx_agg[currency]["refund"],
              tx_agg[currency]["count"]),
             f"reconcile/{currency}: 分币种收支汇总 equals 账单明细 aggregate")
        c.eq((row["收入(数值,最小单位)"], row["支出(数值,最小单位)"], row["退款冲减(数值,最小单位)"],
              row["净收支(数值,最小单位)"], row["收支笔数"]),
             (mv_agg[currency]["income"], mv_agg[currency]["expense"], mv_agg[currency]["refund"],
              mv_agg[currency]["income"] - mv_agg[currency]["expense"] + mv_agg[currency]["refund"],
              mv_agg[currency]["count"]),
             f"reconcile/{currency}: 分币种收支汇总 equals 账户资金变动 aggregate")

    cat_agg = defaultdict(lambda: {"income": 0, "expense": 0, "refund": 0, "net": 0, "count": 0})
    for row in cat_rows:
        currency = row["币种"]
        cat_agg[currency]["income"] += row["收入(数值,最小单位)"]
        cat_agg[currency]["expense"] += row["支出(数值,最小单位)"]
        cat_agg[currency]["refund"] += row["退款冲减(数值,最小单位)"]
        cat_agg[currency]["net"] += row["净收支(数值,最小单位)"]
        cat_agg[currency]["count"] += row["明细笔数"]
    for currency, row in cur_by_ccy.items():
        c.eq((cat_agg[currency]["income"], cat_agg[currency]["expense"], cat_agg[currency]["refund"], cat_agg[currency]["net"]),
             (row["收入(数值,最小单位)"], row["支出(数值,最小单位)"], row["退款冲减(数值,最小单位)"], row["净收支(数值,最小单位)"]),
             f"reconcile/{currency}: 分类汇总 totals equal 分币种收支汇总")

    # Movement totals per currency (transfers included; adjustment included).
    mv_total = defaultdict(int)
    for row in mv_rows:
        mv_total[row["币种"]] += row["资金变动(数值,最小单位)"]
    c.eq(dict(mv_total), {"CNY": 1658466, "AUD": 10500}, "reconcile: per-currency movement totals")
    c.eq(sum(mv_total.values()), 1658466 + 10500, "reconcile: movements total across CNY/AUD (never shown as a mixed total in sheets)")

    # ---- Formula-prefix / text safety ---------------------------------------------
    type_stats = check_cell_types(c, wb, "sample")
    hits = prefix_hits(c, wb, "sample")
    note_prefixes = [hit for hit in hits if hit["sheet"] == "账单明细" and hit["cell"].startswith("Q")]
    c.eq(sorted(hit["cell"] for hit in note_prefixes), sorted(["Q2", "Q8", "Q9", "Q10"]),
         "sample: four 账单明细 notes start with = + - @ and are all literal text")
    c.eq(sorted(hit["text"][:1] for hit in note_prefixes), ["+", "-", "=", "@"],
         "sample: all four formula-prefix flavours covered in main sample")
    c.check(all(hit["data_type"] == "s" for hit in hits), "sample: every formula-prefixed-looking text cell is data_type 's'")
    c.check(len(type_stats["formula_cells"]) == 0, "sample: no formula cells anywhere")
    c.eq(type_stats["numeric_cell_count"], 57, "sample: exactly 57 numeric cells (11 bill + 11 movement + 10 currency + 25 category)")
    c.eq(type_stats["max_abs_numeric"], 1800000, "sample: largest numeric magnitude is 1,800,000 (well within 2^53-1)")

    report["sample"] = {
        "file_bytes": SAMPLE.stat().st_size,
        "sha256": sha256(SAMPLE),
        "dimensions": {ws.title: [ws.max_row, ws.max_column] for ws in wb.worksheets},
        "numeric_cells": type_stats["numeric_cell_count"],
        "max_abs_numeric": type_stats["max_abs_numeric"],
        "formula_prefixed_cells_total": len(hits),
        "formula_prefixed_notes": note_prefixes,
        "reconciliation": {
            "currency_summary_matches_transactions": True,
            "currency_summary_matches_movements": True,
            "category_totals_match_currency_summary": True,
            "CNY_income_minor": 1800000,
            "CNY_expense_minor": 96534,
            "CNY_refund_minor": 3000,
            "CNY_net_minor": 1706466,
            "AUD_net_minor": 0,
            "movement_totals_minor": dict(mv_total),
        },
    }


def verify_edge(c: Checks, report: dict) -> None:
    print("\n== edge-cases.xlsx (numeric boundaries & text safety, openpyxl)")
    wb = load_workbook(EDGE, data_only=False)
    c.eq(wb.sheetnames, SHEET_NAMES, "edge: sheet names & order")
    tx_ws, mv_ws, cur_ws, cat_ws = wb.worksheets
    check_header_and_layout(c, tx_ws, "edge/账单明细", TX_HEADERS, TX_WIDTHS, 9, "A1:S9", 8)
    check_header_and_layout(c, mv_ws, "edge/账户资金变动", MV_HEADERS, MV_WIDTHS, 9, "A1:L9", 8)
    check_header_and_layout(c, cur_ws, "edge/分币种收支汇总", CUR_HEADERS, CUR_WIDTHS, 8, "A1:K8", 7)
    check_header_and_layout(c, cat_ws, "edge/分类汇总", CAT_HEADERS, CAT_WIDTHS, 8, "A1:M8", 7)

    _, tx_rows, tx_cells = get_rows(tx_ws)
    tx_by_id = {row["交易ID"]: row for row in tx_rows}
    c.eq(list(tx_by_id), list(EDGE_TX), "edge: transaction ids in order")
    for tx_id, (numeric, exact, target_numeric, target_exact, status) in EDGE_TX.items():
        row = tx_by_id[tx_id]
        c.eq(row["金额(数值,最小单位)"], numeric, f"edge/{tx_id}: numeric amount (None = intentionally blank)")
        c.eq(row["金额(精确,原币)"], exact, f"edge/{tx_id}: exact amount text")
        c.eq(row["目标金额(数值,最小单位)"], target_numeric, f"edge/{tx_id}: target numeric amount")
        c.eq(row["目标金额(精确,原币)"], target_exact, f"edge/{tx_id}: target exact amount")
        c.eq(row["数值状态"], status, f"edge/{tx_id}: status")
        c.eq(row["发生时间(ISO 8601)"][-6:], "+08:00", f"edge/{tx_id}: timestamp carries report timezone offset")
        c.eq(row["发生时间(ISO 8601)"][:10], "2026-12-0" + tx_id[-1], f"edge/{tx_id}: occurredAt date")
    # Boundary verdicts spelled out.
    c.check(isinstance(tx_by_id["edge-0001"]["金额(数值,最小单位)"], int) and tx_by_id["edge-0001"]["金额(数值,最小单位)"] == 9007199254740991,
            "edge: +2^53-1 remains numeric")
    c.eq(tx_by_id["edge-0002"]["金额(数值,最小单位)"], None, "edge: +2^53 numeric cell is blank")
    c.eq(tx_by_id["edge-0002"]["金额(精确,原币)"], "90071992547409.92", "edge: +2^53 exact text has no precision loss")
    c.eq(tx_by_id["edge-0003"]["金额(精确,原币)"], "9223372036854775807", "edge: Int64.max exact text (JPY exponent 0)")
    c.eq(tx_by_id["edge-0004"]["金额(精确,原币)"], "-10.123", "edge: KWD exponent 3 exact text")
    c.eq(tx_by_id["edge-0005"]["金额(精确,原币)"], "-9223372036854775.807", "edge: Int64.max BHD exponent 3 exact text")
    c.eq(tx_by_id["edge-0006"]["金额(精确,原币)"], "-92233720368547758.08", "edge: Int64.min exact text via magnitude")
    c.eq(tx_by_id["edge-0007"]["金额(数值,最小单位)"], -9007199254740991, "edge: -2^53+1 remains numeric")
    c.eq(tx_by_id["edge-0008"]["金额(数值,最小单位)"], -1, "edge: ordinary small amount still numeric")

    # Warning style on the first overflow status cell, plain body style on an OK status cell.
    status_cell = tx_ws["S3"]  # edge-0002
    c.eq(status_cell.value, OVERFLOW_STATUS, "edge: warning status cell text")
    c.check(status_cell.fill.fill_type == "solid" and status_cell.fill.fgColor.rgb == WARNING_FILL,
            "edge: overflow status cell has amber warning fill")
    c.check(status_cell.font.color is not None and status_cell.font.color.rgb == WARNING_FONT,
            "edge: overflow status cell has dark red font")
    c.check(tx_ws["S2"].fill.fill_type in (None, "none"), "edge: OK status cell has no warning fill")
    c.check(tx_ws["G3"].value is None and tx_ws["G3"].border.left.style == "thin",
            "edge: blank numeric cell keeps border so the table does not visibly break")

    # Text-safety expectations.
    note_cells = []
    for row_index, row in enumerate(tx_rows, start=2):
        for column, expected in EDGE_TEXT[row["交易ID"]].items():
            c.eq(row[column], expected, f"edge/{row['交易ID']}: {column} round-trips exactly")
            column_index = TX_HEADERS.index(column) + 1
            cell = tx_ws.cell(row=row_index, column=column_index)
            c.eq(cell.data_type, "s", f"edge/{row['交易ID']}/{column}: literal text data_type 's'")
            if column == "备注":
                note_cells.append(cell.coordinate)
    c.eq(note_cells, [f"Q{i}" for i in range(2, 10)], "edge: all eight notes are literal string cells")

    # Formula-like text is never a formula; every such cell is data_type 's'.
    type_stats = check_cell_types(c, wb, "edge")
    hits = prefix_hits(c, wb, "edge")
    edge_note_hits = [hit for hit in hits if hit["sheet"] == "账单明细" and hit["cell"].startswith("Q")]
    c.eq(len(edge_note_hits), 6, "edge: six formula-prefixed notes (= + - @ tab) are literal strings; the other two cover quotes/newlines/controls")
    c.check(all(hit["data_type"] == "s" for hit in hits), "edge: every prefix-looking text cell is data_type 's'")
    c.eq(type_stats["formula_cells"], [], "edge: no formula cells anywhere")
    # Values that require escaping stay byte-exact.
    c.eq(tx_by_id["edge-0004"]["备注"], "-2+3", "edge: '-2+3' is text, not arithmetic")
    c.eq(tx_by_id["edge-0008"]["备注"],
         "控制字符[\ufffd]应替换为 U+FFFD；CRLF 换行\n第二行；长文本：" + "账" * 200 + "。",
         "edge: control char -> U+FFFD, CRLF -> LF, long text preserved")
    c.eq(len(tx_by_id["edge-0008"]["备注"]), 236, "edge: long note length 236 chars")
    c.check("& <tag>" in tx_by_id["edge-0007"]["备注"], "edge: XML specials < > & survive round-trip")
    c.check("\"dq\" 'sq'" in tx_by_id["edge-0007"]["备注"], "edge: ASCII double/single quotes survive round-trip")
    c.check("🍜" in tx_by_id["edge-0007"]["备注"], "edge: non-BMP emoji survives round-trip")
    c.eq(tx_by_id["edge-0005"]["商家/交易对象"], "  前后留白  ", "edge: leading/trailing spaces preserved (xml:space=preserve)")
    c.eq(tx_by_id["edge-0008"]["商家/交易对象"], "  前导与尾随空格  ", "edge: leading/trailing spaces preserved on another cell")
    c.eq(tx_by_id["edge-0006"]["备注"], "\t=1+1 前导制表符", "edge: leading tab preserved")
    c.eq(tx_by_id["edge-0006"]["标签"], "_x005F_x000A_", "edge: literal _x000A_ read back escaped (openpyxl does not unescape ST_Xstring; Excel displays literal)")
    c.eq(tx_by_id["edge-0007"]["备注"].count("\r"), 0, "edge: CRLF normalised to LF")

    # Movements boundary fallback.
    _, mv_rows, _ = get_rows(mv_ws)
    c.eq(len(mv_rows), 8, "edge: 8 movement rows")
    for row, tx_id in zip(mv_rows, EDGE_MOVEMENT_NUMERIC):
        numeric, exact = EDGE_MOVEMENT_NUMERIC[tx_id]
        c.eq(row["交易ID"], tx_id, f"edge/movement/{tx_id}: id")
        c.eq(row["资金变动(数值,最小单位)"], numeric, f"edge/movement/{tx_id}: numeric fallback")
        c.eq(row["资金变动(精确,原币)"], exact, f"edge/movement/{tx_id}: exact text")
        c.eq(row["数值状态"], OK_STATUS if numeric is not None else OVERFLOW_STATUS, f"edge/movement/{tx_id}: status")
    c.eq(mv_rows[5]["方向"], "流出", "edge: Int64.min movement is 流出")
    c.eq(mv_rows[5]["业务角色"], "余额调整", "edge: Int64.min movement role")

    # Currency summary boundary fallback.
    _, cur_rows, _ = get_rows(cur_ws)
    c.eq([row["币种"] for row in cur_rows], list(EDGE_CURRENCY), "edge: currency summary rows")
    for row in cur_rows:
        expected = EDGE_CURRENCY[row["币种"]]
        actual = (
            row["收入(数值,最小单位)"], row["收入(精确)"],
            row["支出(数值,最小单位)"], row["支出(精确)"],
            row["退款冲减(数值,最小单位)"], row["退款冲减(精确)"],
            row["净收支(数值,最小单位)"], row["净收支(精确)"],
            row["收支笔数"], row["数值状态"],
        )
        c.eq(actual, expected, f"edge/currency/{row['币种']}: summary row")
    # No total row and no mixed-currency total.
    c.check(all(row["币种"] != "合计" for row in cur_rows), "edge: no mixed-currency total row")
    # Arithmetic of the summary values (using arbitrary-precision Python ints).
    for row in cur_rows:
        if row["收入(数值,最小单位)"] is not None and row["净收支(数值,最小单位)"] is not None:
            c.eq(row["净收支(数值,最小单位)"],
                 row["收入(数值,最小单位)"] - row["支出(数值,最小单位)"] + row["退款冲减(数值,最小单位)"],
                 f"edge/currency/{row['币种']}: net = income - expense + refund")

    # Category summary boundary fallback.
    _, cat_rows, _ = get_rows(cat_ws)
    c.eq([(row["币种"], row["分类"]) for row in cat_rows], list(EDGE_CATEGORY), "edge: category summary rows")
    for row in cat_rows:
        key = (row["币种"], row["分类"])
        expected = EDGE_CATEGORY[key]
        actual = (
            row["分类方向"],
            row["收入(数值,最小单位)"], row["收入(精确)"],
            row["支出(数值,最小单位)"], row["支出(精确)"],
            row["退款冲减(数值,最小单位)"], row["退款冲减(精确)"],
            row["净收支(数值,最小单位)"], row["净收支(精确)"],
            row["明细笔数"], row["数值状态"],
        )
        c.eq(actual, expected, f"edge/category{key}: summary row")

    c.eq(type_stats["numeric_cell_count"], 66, "edge: exactly 66 numeric cells")
    c.eq(type_stats["max_abs_numeric"], 9007199254740991, "edge: largest numeric cell is exactly 2^53-1 (nothing larger is numeric)")

    report["edge"] = {
        "file_bytes": EDGE.stat().st_size,
        "sha256": sha256(EDGE),
        "dimensions": {ws.title: [ws.max_row, ws.max_column] for ws in wb.worksheets},
        "numeric_cells": type_stats["numeric_cell_count"],
        "max_abs_numeric": type_stats["max_abs_numeric"],
        "formula_prefixed_cells_total": len(hits),
        "numeric_overflow_rows_账单明细": [key for key, value in EDGE_TX.items() if value[0] is None],
        "text_edge_highlights": {
            "formula_notes": ["=1+1", "=HYPERLINK(...)", "+SUM(A1:A2)", "-2+3", "@SUM(A1:A2)", "\\t=1+1 前导制表符"],
            "xml_escaped": "A&B <商家> \"引号\" 'apos'",
            "newline": "第一行\\n第二行 (LF only; CRLF normalised)",
            "control_char": "U+0001 -> U+FFFD",
            "literal_ST_Xstring_escape": "_x000A_ written as _x005F_x000A_ (openpyxl reads the escaped form)",
            "leading_trailing_spaces": "preserved (xml:space=preserve)",
            "emoji": "🍜 preserved",
        },
    }


def verify_empty(c: Checks, report: dict) -> None:
    print("\n== empty-export.xlsx (header-only, openpyxl)")
    wb = load_workbook(EMPTY, data_only=False)
    c.eq(wb.sheetnames, SHEET_NAMES, "empty: sheet names & order")
    c.check("空结果" in (wb.properties.title or ""), "empty: doc title")
    specs = [
        (wb.worksheets[0], "empty/账单明细", TX_HEADERS, TX_WIDTHS),
        (wb.worksheets[1], "empty/账户资金变动", MV_HEADERS, MV_WIDTHS),
        (wb.worksheets[2], "empty/分币种收支汇总", CUR_HEADERS, CUR_WIDTHS),
        (wb.worksheets[3], "empty/分类汇总", CAT_HEADERS, CAT_WIDTHS),
    ]
    for ws, label, headers, widths in specs:
        check_header_and_layout(c, ws, label, headers, widths, 1, None, 0)
    type_stats = check_cell_types(c, wb, "empty")
    c.eq(type_stats["numeric_cell_count"], 0, "empty: no numeric cells (no zero placeholders)")
    c.eq(type_stats["text_cell_count"], 19 + 12 + 11 + 13, "empty: only header text cells (55)")
    c.check(all(ws.max_row == 1 for ws in wb.worksheets), "empty: every sheet has exactly one header row")
    c.check(all(ws.freeze_panes == "A2" for ws in wb.worksheets), "empty: header freeze applies to empty export")
    c.check(all(ws.auto_filter.ref is None for ws in wb.worksheets), "empty: no AutoFilter over a header-only range")

    report["empty"] = {
        "file_bytes": EMPTY.stat().st_size,
        "sha256": sha256(EMPTY),
        "dimensions": {ws.title: [ws.max_row, ws.max_column] for ws in wb.worksheets},
        "header_only": True,
    }


def verify_pandas(c: Checks) -> None:
    print("\n== pandas.read_excel (second consumer path, openpyxl engine)")
    try:
        import pandas as pd
    except Exception as exc:  # pragma: no cover - dependency should exist in bundled Python
        c.check(False, f"pandas import failed: {exc}")
        return
    frames = pd.read_excel(SAMPLE, sheet_name=None, header=0)
    c.eq(list(frames.keys()), SHEET_NAMES, "pandas: sheet names")
    c.eq([frames[name].shape for name in SHEET_NAMES], [(9, 19), (11, 12), (2, 11), (5, 13)], "pandas: sample sheet shapes")
    c.eq(int(frames["分币种收支汇总"].loc[0, "净收支(数值,最小单位)"]), 1706466, "pandas: CNY net value")
    c.eq(int(frames["分类汇总"]["净收支(数值,最小单位)"].sum()), 1706466, "pandas: category net sum")
    c.eq(str(frames["账单明细"].loc[0, "备注"]), SAMPLE_NOTES["txn-0001"], "pandas: formula-prefix note reads as literal text")
    empty_frames = pd.read_excel(EMPTY, sheet_name=None, header=0)
    c.eq([empty_frames[name].shape for name in SHEET_NAMES], [(0, 19), (0, 12), (0, 11), (0, 13)], "pandas: empty export shapes")
    edge_frames = pd.read_excel(EDGE, sheet_name=None, header=0)
    c.eq([edge_frames[name].shape for name in SHEET_NAMES], [(8, 19), (8, 12), (7, 11), (7, 13)], "pandas: edge export shapes")


def main() -> int:
    print("Ledger XLSX prototype — independent verification")
    print(f"Python {platform.python_version()} | openpyxl {openpyxl_version} | pandas (below)")
    c = Checks()
    report: dict = {
        "generated_by": "Prototypes/XLSX/Scripts/verify_xlsx.py",
        "environment": {
            "python": platform.python_version(),
            "openpyxl": openpyxl_version,
            "platform": platform.platform(),
            "machine": platform.machine(),
        },
        "limits": {"safe_integer": SAFE_LIMIT},
    }

    for path in (SAMPLE, EDGE, EMPTY):
        c.check(path.is_file(), f"artifact exists: {path}")

    for path, names, fragment in (
        (SAMPLE, SHEET_NAMES, "Ledger 账单导出"),
        (EDGE, SHEET_NAMES, "边界"),
        (EMPTY, SHEET_NAMES, "空结果"),
    ):
        print(f"\n== ZIP/XML package checks: {path.name}")
        check_package(c, path, names, fragment)

    verify_sample(c, report)
    verify_edge(c, report)
    verify_empty(c, report)
    verify_pandas(c)

    report["checks_passed"] = c.passed
    report["checks_failed"] = len(c.failures)
    report["failures"] = c.failures
    report["result"] = "PASS" if not c.failures else "FAIL"
    VERIFY_DIR.mkdir(parents=True, exist_ok=True)
    (VERIFY_DIR / "openpyxl-report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )

    print("\n" + "=" * 72)
    if c.failures:
        print(f"RESULT: FAIL — {c.passed} checks passed, {len(c.failures)} failed")
        for failure in c.failures:
            print(f"  - {failure}")
        return 1
    print(f"RESULT: PASS — {c.passed} checks passed, 0 failed")
    print(f"report: {VERIFY_DIR / 'openpyxl-report.json'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
