local M = {}

local gumbo = require("gumbo")

local ns = vim.api.nvim_create_namespace("nww_links")


local function norm_ws(s)
    s = s or ""
    s = s:gsub("\r", "")
    s = s:gsub("%s+", " ")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

local function decode_entities(s)
    s = s:gsub("&nbsp;", " ")
        :gsub("&amp;", "&")
        :gsub("&lt;", "<")
        :gsub("&gt;", ">")
        :gsub("&quot;", '"')
        :gsub("&#39;", "'")
    return s
end

local function find_by_id(node, id)
  if not node or node.type ~= "element" then
    local kids = node and (node.childNodes or node.children)
    if kids then
      for _, ch in ipairs(kids) do
        local r = find_by_id(ch, id)
        if r then return r end
      end
    end
    return nil
  end

  local a = node.attributes or node.attrs or {}
  if a.id == id or a["id"] == id then return node end

  local kids = node.childNodes or node.children
  if kids then
    for _, ch in ipairs(kids) do
      local r = find_by_id(ch, id)
      if r then return r end
    end
  end
  return nil
end

local function children(node)
    return node.childNodes or node.children
end

local function attrs(node)
    return node.attributes or node.attrs
end

local function tag(node)
    return node.tag or node.tagName
end

local function ntype(node)
    return node.type
end

local function is_element(node, t)
    return node and ntype(node) == "element" and tag(node) == t
end

local function url_join(base, href)
    if not href or href == "" then return nil end
    if href:match("^https?://") then return href end
    if href:match("^mailto:") or href:match("^javascript:") then return href end
    local res = vim.system({
        "python3", "-c",
        "import urllib.parse,sys;print(urllib.parse.urljoin(sys.argv[1],sys.argv[2]))",
        base, href
    }, { text = true }):wait()
    return (res.stdout or ""):gsub("%s+$", "")
end


local function render_dom(doc, base_url)
    local lines = {}
    local link_marks = {}
    local cur = ""
    local row = 0

    local function flush()
        cur = norm_ws(decode_entities(cur))
        if cur ~= "" then
            lines[#lines + 1] = cur
            row = row + 1
        end
        cur = ""
    end

    local function blank()
        flush()
        if #lines == 0 or lines[#lines] ~= "" then
            lines[#lines + 1] = ""
            row = row + 1
        end
    end

    local function append_text(s)
        s = decode_entities(s or "")
        if s == "" then return end

        -- if text contains newlines, turn them into real lines
        if s:find("\n") then
            for part in s:gmatch("([^\n]*)\n?") do
                part = norm_ws(part)
                if part ~= "" then
                    if cur ~= "" and not cur:match("%s$") then cur = cur .. " " end
                    cur = cur .. part
                end
                flush() -- newline => commit line
            end
            return
        end

        if cur ~= "" and not cur:match("%s$") then cur = cur .. " " end
        cur = cur .. s
    end

    local function render_inline(node)
        if not node then return end
        local t = ntype(node)
        if t == "text" or t == "whitespace" then
            append_text(node.data)
            return
        end
        if t ~= "element" and t ~= "document" then return end

        local tg = tag(node)

        if tg == "br" then
            flush()
            return
        end

        if tg == "a" then
            local a = attrs(node) or {}
            local href = a.href or a["href"]
            local url = url_join(base_url, href)

            local before = cur
            local start_col = #before

            local kids = children(node)
            if kids then
                for _, ch in ipairs(kids) do render_inline(ch) end
            end

            local after = cur
            local end_col = #after

            if url and end_col > start_col then
                link_marks[#link_marks + 1] = {
                    row = row, col_start = start_col, col_end = end_col, url = url
                }
            end
            return
        end

        local kids = children(node)
        if kids then
            for _, ch in ipairs(kids) do render_inline(ch) end
        end
    end

    local function render_block(node, indent)
        indent = indent or ""
        if not node then return end
        local t = ntype(node)

        if t == "text" or t == "whitespace" then
            append_text(node.data)
            return
        end
        if t ~= "element" and t ~= "document" then return end

        local tg = tag(node)

        if tg == "script" or tg == "style" or tg == "noscript" then return end
        if tg == "nav" or tg == "footer" then
            return
        end

        if tg == "h1" or tg == "h2" or tg == "h3" or tg == "h4" then
            blank()
            local kids = children(node)
            if kids then for _, ch in ipairs(kids) do render_inline(ch) end end
            flush()
            local last = lines[#lines] or ""
            lines[#lines + 1] = string.rep("=", math.min(#last, 60))
            row = row + 1
            blank()
            return
        end

        if tg == "p" then
            blank()
            local kids = children(node)
            if kids then for _, ch in ipairs(kids) do render_inline(ch) end end
            flush()
            blank()
            return
        end

        if tg == "li" then
            flush()
            cur = indent .. "• "
            local kids = children(node)
            if kids then
                for _, ch in ipairs(kids) do
                    if ntype(ch) == "element" and (tag(ch) == "ul" or tag(ch) == "ol") then
                        flush()
                        render_block(ch, indent .. "  ")
                    else
                        render_inline(ch)
                    end
                end
            end
            flush()
            return
        end

        if tg == "ul" or tg == "ol" then
            blank()
            local kids = children(node)
            if kids then
                for _, ch in ipairs(kids) do
                    if is_element(ch, "li") then
                        render_block(ch, indent)
                    end
                end
            end
            blank()
            return
        end

        if tg == "pre" or tg == "code" then
            blank()
            local function collect_raw(n, out)
                out = out or {}
                if not n then return out end
                local tt = ntype(n)
                if tt == "text" or tt == "whitespace" then
                    out[#out + 1] = n.data
                else
                    local kids = children(n)
                    if kids then for _, ch in ipairs(kids) do collect_raw(ch, out) end end
                end
                return out
            end
            local raw = table.concat(collect_raw(node), "")
            raw = raw:gsub("\r", "")
            for line in raw:gmatch("([^\n]*)\n?") do
                lines[#lines + 1] = line
                row = row + 1
            end
            blank()
            return
        end

        local kids = children(node)
        if kids then
            for _, ch in ipairs(kids) do
                local cht = ntype(ch)
                if cht == "element" then
                    local chtg = tag(ch)
                    if chtg == "p" or chtg == "ul" or chtg == "ol" or chtg:match("^h%d$") or chtg == "pre" then
                        render_block(ch, indent)
                    else
                        render_inline(ch)
                    end
                else
                    render_inline(ch)
                end
            end
        end
    end

    render_block(doc.documentElement, "")

    flush()
    return lines, link_marks
end

local function apply_link_marks(buf, link_marks)
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for _, m in ipairs(link_marks) do
        vim.api.nvim_buf_set_extmark(buf, ns, m.row, m.col_start, {
            end_row = m.row,
            end_col = m.col_end,
            hl_group = "Underlined",
            user_data = { url = m.url },
        })
    end
end

local function link_under_cursor(buf)
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    row = row - 1
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, { row, col }, { row, col }, { details = true })
    for _, mk in ipairs(marks) do
        local d = mk[4]
        if d and d.user_data and d.user_data.url then
            return d.user_data.url
        end
    end
end


local function html_parse(html, base_url)
    local doc = gumbo.parse(html)
    local lines, link_marks = render_dom(doc, base_url)
    return lines, link_marks
end

local function get(url)
    local res = vim.system({ "curl", "--silent", "--show-error", "--location", url }, { text = true }):wait()
    local html = res.stdout or ""
    local lines, link_marks = html_parse(html, url)
    return lines, link_marks
end

M.visit = function(url)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.cmd("vsplit")
    vim.api.nvim_set_current_buf(buf)

    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "nww"
    local lines, link_marks = get(url)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    apply_link_marks(buf, link_marks)

    local function follow()
        local u = link_under_cursor(buf)
        if u then M.visit(u) end
    end

    vim.keymap.set("n", "q", "<cmd>bd<cr>", { buffer = buf, silent = true })
    vim.keymap.set("n", "<cr>", follow, { buffer = buf, silent = true })
    vim.keymap.set("n", "gx", follow, { buffer = buf, silent = true })
end

M.setup = function() end

return M
