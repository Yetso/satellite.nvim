local api = vim.api
local fn = vim.fn

local util = require 'satellite.util'
local async = require 'satellite.async'

require 'satellite.autocmd.search'

local HIGHLIGHT = 'SatelliteSearch'
local HIGHLIGHT_CURRENT = 'SatelliteSearchCurrent'

--- @class Satellite.Handlers.SearchConfig: Satellite.Handlers.BaseConfig
--- @field symbols table<integer, string?>
local config = {
  enable = true,
  overlap = true,
  priority = 10,
  symbols = { '⠂', '⠅', '⠇', '⠗', '⠟', '⠿' },
}

--- @class Satellite.Handlers.Search.CacheElem
--- @field changedtick integer
--- @field pattern string
--- @field matches table<integer,integer> Match count by line number
--- @field lnums integer[] Matching line numbers in ascending order

--- @type table<integer, Satellite.Handlers.Search.CacheElem>
local cache = {}

-- Pattern of the latest match scan of each buffer, used to abandon scans for
-- an outdated pattern.
local scans = {} --- @type table<integer,string>

-- Latest update of each window, used to abandon superseded updates.
local update_seq = 0
local updates = {} --- @type table<integer,integer>

local function is_search_mode()
  if
    vim.o.incsearch
    and vim.o.hlsearch
    and api.nvim_get_mode().mode == 'c'
    and vim.tbl_contains({ '/', '?' }, fn.getcmdtype())
  then
    return true
  end
  return false
end

--- @param pattern string
--- @return string
local function smartcaseify(pattern)
  if pattern and vim.o.ignorecase and vim.o.smartcase then
    -- match() does not use 'smartcase' so we must handle it
    local smartcase = pattern:find('[A-Z]') ~= nil
    if smartcase and not vim.startswith(pattern, '\\C') then
      return '\\C' .. pattern
    end
  end
  return pattern
end

--- @return string
local function get_pattern()
  if is_search_mode() then
    return fn.getcmdline()
  end
  return vim.v.hlsearch == 1 and fn.getreg('/') --[[@as string]]
    or ''
end

--- @async
--- @param bufnr integer
--- @param pattern? string
--- @return table<integer,integer>? matches nil if the buffer is being scanned for a newer pattern
--- @return integer[]? lnums
local function update_matches(bufnr, pattern)
  pattern = pattern or get_pattern()
  pattern = smartcaseify(pattern)

  if
    cache[bufnr]
    and cache[bufnr].changedtick == vim.b[bufnr].changedtick
    and (not pattern or cache[bufnr].pattern == pattern)
  then
    return cache[bufnr].matches, cache[bufnr].lnums
  end

  local matches = {} --- @type table<integer,integer>
  local lnums = {} --- @type integer[]

  if pattern and pattern ~= '' then
    local lines = api.nvim_buf_get_lines(bufnr, 0, -1, true)

    local pred = util.winbuf_pred(bufnr)
    scans[bufnr] = pattern

    for lnum, line in async.ipairs(lines) do
      if scans[bufnr] ~= pattern then
        -- The scan for the newer pattern refreshes the scrollbar when done.
        return
      end
      if pred() == false then
        return {}, {}
      end
      local count = 1
      repeat
        local ok, col = pcall(fn.match, line, pattern, 0, count)
        if not ok then
          -- Make sure no lines match any error-causing regex pattern.
          matches[lnum] = 0
          break
        elseif col ~= -1 then
          matches[lnum] = (matches[lnum] or 0) + 1
        end
        if count >= #config.symbols then
          break
        end
        count = count + 1
      until col == -1
      if matches[lnum] then
        lnums[#lnums + 1] = lnum
      end
    end
  end

  cache[bufnr] = {
    pattern = pattern,
    changedtick = vim.b[bufnr].changedtick,
    matches = matches,
    lnums = lnums,
  }

  return matches, lnums
end

--- @async
--- @param update fun()
local function refresh(update)
  update_matches(api.nvim_get_current_buf())
  update()
end

--- @class Satellite.Handler.Search : Satellite.Handler
local handler = {
  name = 'search',
}

local function setup_hl()
  api.nvim_set_hl(0, HIGHLIGHT, {
    default = true,
    fg = api.nvim_get_hl(0, { name = 'Search', link = false }).bg,
  })

  -- Neovim names the current match group CurSearch, SearchCurrent is only
  -- kept for color schemes that define it.
  local sc_hl = api.nvim_get_hl(0, { name = 'SearchCurrent', link = false })
  if not next(sc_hl) then
    sc_hl = api.nvim_get_hl(0, { name = 'CurSearch', link = false })
  end
  if next(sc_hl) then
    api.nvim_set_hl(0, HIGHLIGHT_CURRENT, {
      default = true,
      fg = sc_hl.bg,
    })
  end
end

function handler.setup(config0, update)
  config = vim.tbl_deep_extend('force', config, config0)
  handler.config = config

  local group = api.nvim_create_augroup('satellite_search', {})

  api.nvim_create_autocmd('ColorScheme', {
    group = group,
    callback = setup_hl,
  })

  setup_hl()

  api.nvim_create_autocmd('User', {
    group = group,
    pattern = 'Search',
    callback = vim.schedule_wrap(function()
      async.run(refresh, update)
    end),
  })
end

--- @class SearchMark
--- @field count integer
--- @field highlight? string
--- @field unique? boolean
--- @field symbol? string

--- @async
function handler.update(bufnr, winid)
  update_seq = update_seq + 1
  local update = update_seq
  updates[winid] = update

  local matches, lnums = update_matches(bufnr)
  if not matches or not lnums then
    return
  end

  if not api.nvim_buf_is_valid(bufnr) or not api.nvim_win_is_valid(winid) then
    return {}
  end

  local marks = {} --- @type SearchMark[]

  local cursor_lnum = api.nvim_win_get_cursor(winid)[1]

  local pred = util.winbuf_pred(bufnr, winid)
  local map_row = util.row_to_barpos_mapper(winid)

  for _, lnum in async.ipairs(lnums) do
    if updates[winid] ~= update then
      -- A newer update of this window started while this one yielded.
      return
    end
    if pred() == false then
      return {}
    end
    local count = matches[lnum]
    local pos = map_row(lnum - 1)

    local count0 = count
    if marks[pos] and marks[pos].count then
      count0 = count0 + marks[pos].count
    end

    if lnum == cursor_lnum then
      marks[pos] = {
        count = count0,
        highlight = HIGHLIGHT_CURRENT,
        unique = true,
      }
    elseif count0 <= #config.symbols then
      marks[pos] = {
        count = count0,
      }
    end
  end

  -- The last iteration can yield, so a newer update may have started since the
  -- last check. Clearing its marker would make it drop its own result.
  if updates[winid] ~= update then
    return
  end
  updates[winid] = nil

  local ret = {} --- @type Satellite.Mark[]

  for pos, mark in pairs(marks) do
    ret[#ret + 1] = {
      pos = pos,
      unique = mark.unique,
      highlight = mark.highlight or HIGHLIGHT,
      symbol = mark.symbol or config.symbols[mark.count] or assert(config.symbols[#config.symbols]),
    }
  end

  return ret
end

require('satellite.handlers').register(handler)
