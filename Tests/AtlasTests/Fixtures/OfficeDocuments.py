"""Synthetic, nonprivate OOXML inputs for DotOfficeDocumentTests."""
from pathlib import Path
import sys
import zipfile
from xml.sax.saxutils import escape

import openpyxl
import pptx

folder = Path(sys.argv[1])


def word(name, text):
    with zipfile.ZipFile(folder / name, "w", zipfile.ZIP_DEFLATED) as package:
        package.writestr("[Content_Types].xml", """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
              <Default Extension="xml" ContentType="application/xml"/>
              <Override PartName="/word/document.xml"
                ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
            </Types>""")
        package.writestr("word/document.xml", f"""
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
                <w:body><w:p><w:r><w:t>{escape(text)}</w:t></w:r></w:p></w:body>
            </w:document>""")


word("outline.docx", "Word outline")
word("clip.docx", "x" * 32767 + "💬")
word("private.docx", "password: example")
word("oversized.docx", "x" * (2 * 1024 * 1024))
presentation = pptx.Presentation()
slide = presentation.slides.add_slide(presentation.slide_layouts[0])
slide.shapes.title.text = "Release schedule"
presentation.save(folder / "slides.pptx")
workbook = openpyxl.Workbook()
sheet = workbook.active
sheet.title = "Fruit inventory"
sheet.append(["Item", "Count"])
sheet.append(["Pear", 42])
workbook.save(folder / "inventory.xlsx")
