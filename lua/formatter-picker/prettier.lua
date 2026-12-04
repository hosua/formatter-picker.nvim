--- Prettier picks its parser from the file extension, so a file whose
--- extension it does not know (demo.scene) fails with UndefinedParserError
--- even when the text is plain JSON. The picker passes --parser itself when
--- prettier was picked for this file, name or extension, or when Neovim finds
--- no filetype for the path either. The parser comes from the buffer's
--- filetype, else jsonc when the text starts like JSON (after any // or /* */
--- comments). A filetype-wide pick is left alone: prettier knows those files.
--- Pure.
local M = {}

--- Filetype -> prettier parser.
M.PARSERS = {
  css = "css",
  graphql = "graphql",
  handlebars = "glimmer",
  html = "html",
  javascript = "babel",
  javascriptreact = "babel",
  json = "json",
  json5 = "json5",
  jsonc = "jsonc",
  less = "less",
  markdown = "markdown",
  scss = "scss",
  typescript = "typescript",
  typescriptreact = "typescript",
  vue = "vue",
  yaml = "yaml",
}

--- Does the text start like JSON, after any // or /* */ comments?
--- @param lines string[] the first lines of the buffer
--- @return boolean
function M.looks_like_json(lines)
  local text = table.concat(lines, "\n")
  text = text:gsub("/%*.-%*/", ""):gsub("//[^\n]*", "")
  return text:match "^%s*[%[{]" ~= nil
end

--- Extra args for prettier/prettierd (conform `append_args`). Empty unless
--- prettier would have to guess the parser from an extension it does not
--- know. prettierd only takes the `--parser=x` form; `--parser x` is read as
--- a second file path.
--- @param ctx { formatter: string|nil, scope: string|nil, ft_scope: string, path: string|nil, known_filetype: boolean, filetype: string, lines: string[], dry_run: boolean|nil }
--- @return string[]
function M.args(ctx)
  local picked = (ctx.formatter == "prettier" or ctx.formatter == "prettierd") and ctx.scope ~= ctx.ft_scope
  if not picked and ctx.path and ctx.known_filetype then
    return {}
  end
  local parser = M.PARSERS[ctx.filetype]
  -- A filetype_guess dry run asks whether prettier itself takes the file as
  -- that filetype, so no JSON fallback there.
  if not parser and not ctx.dry_run and M.looks_like_json(ctx.lines) then
    parser = "jsonc"
  end
  return parser and { "--parser=" .. parser } or {}
end

return M
