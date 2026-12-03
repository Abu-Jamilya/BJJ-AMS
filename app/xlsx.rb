# frozen_string_literal: true
require 'zlib'

module Club
  # Writes simple Excel workbooks (.xlsx) without extra libraries: each sheet is a title row in
  # bold followed by data rows of strings and numbers. Opens in Excel, Numbers and Google Sheets.
  module XLSX
    module_function

    # sheets: [[name, [header row], [[row], ...]], ...]. Returns the file's bytes.
    def build(sheets)
      files = {
        '[Content_Types].xml' => content_types(sheets.size),
        '_rels/.rels' => %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>),
        'xl/workbook.xml' => workbook(sheets.map(&:first)),
        'xl/_rels/workbook.xml.rels' => workbook_rels(sheets.size),
        'xl/styles.xml' => STYLES
      }
      sheets.each_with_index { |(_, header, rows), i| files["xl/worksheets/sheet#{i + 1}.xml"] = sheet(header, rows) }
      zip(files)
    end

    STYLES = %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs></styleSheet>)

    def content_types(count)
      sheets = (1..count).map { |i| %(<Override PartName="/xl/worksheets/sheet#{i}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>) }.join
      %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>#{sheets}</Types>)
    end

    def workbook(names)
      sheets = names.each_with_index.map do |name, i|
        safe = name.to_s.gsub(%r{[\[\]:*?/\\]}, ' ')[0, 31]
        %(<sheet name="#{escape(safe)}" sheetId="#{i + 1}" r:id="rId#{i + 1}"/>)
      end.join
      %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>#{sheets}</sheets></workbook>)
    end

    def workbook_rels(count)
      rels = (1..count).map { |i| %(<Relationship Id="rId#{i}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet#{i}.xml"/>) }
      rels << %(<Relationship Id="rId#{count + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>)
      %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">#{rels.join}</Relationships>)
    end

    def sheet(header, rows)
      widths = header.each_index.map do |c|
        ([header[c]] + rows.map { |r| r[c] }).map { |v| v.to_s.length }.max.clamp(6, 45) + 2
      end
      cols = widths.each_with_index.map { |w, i| %(<col min="#{i + 1}" max="#{i + 1}" width="#{w}" customWidth="1"/>) }.join
      body = ([header] + rows).each_with_index.map do |row, r|
        cells = row.each_with_index.map { |value, c| cell("#{column(c)}#{r + 1}", value, r.zero?) }.join
        %(<row r="#{r + 1}">#{cells}</row>)
      end.join
      %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><cols>#{cols}</cols><sheetData>#{body}</sheetData></worksheet>)
    end

    def cell(ref, value, bold)
      style = bold ? ' s="1"' : ''
      case value
      when nil then %(<c r="#{ref}"#{style}/>)
      when Integer, Float then %(<c r="#{ref}"#{style}><v>#{value}</v></c>)
      else %(<c r="#{ref}"#{style} t="inlineStr"><is><t xml:space="preserve">#{escape(value)}</t></is></c>)
      end
    end

    # 0 -> A, 25 -> Z, 26 -> AA
    def column(index)
      name = +''
      index += 1
      while index.positive?
        index, rem = (index - 1).divmod(26)
        name.prepend((65 + rem).chr)
      end
      name
    end

    def escape(text)
      text.to_s.encode('UTF-8', invalid: :replace, undef: :replace).gsub(/[\x00-\x08\x0B\x0C\x0E-\x1F]/, '')
          .gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
    end

    # A zip archive with uncompressed ("stored") entries, which is all .xlsx needs.
    def zip(files)
      out = ''.b
      central = ''.b
      files.each do |name, content|
        data = content.b
        crc = Zlib.crc32(data)
        offset = out.bytesize
        header = [0x04034b50, 20, 0x0800, 0, 0, 0x21, crc, data.bytesize, data.bytesize, name.bytesize, 0].pack('VvvvvvVVVvv')
        out << header << name.b << data
        central << [0x02014b50, 20, 20, 0x0800, 0, 0, 0x21, crc, data.bytesize, data.bytesize, name.bytesize, 0, 0, 0, 0, 0, offset].pack('VvvvvvvVVVvvvvvVV') << name.b
      end
      directory_offset = out.bytesize
      out << central
      out << [0x06054b50, 0, 0, files.size, files.size, central.bytesize, directory_offset, 0].pack('VvvvvVVv')
    end
  end
end
