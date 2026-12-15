local api = vim.api

local util = require('satellite.util')

local HIGHLIGHT = 'SatelliteQuickfix'

--- @class Satellite.Handler.Quickfix : Satellite.Handler
local handler = {
  name = 'quickfix',
}

--- @class Satellite.Handlers.QuickfixConfig: Satellite.Handlers.BaseConfig
--- @field signs table<integer, string?>
local config = {
  priority = 60,
  signs = { '-', '=', '≡' },
}

local function setup_hl()
  api.nvim_set_hl(0, HIGHLIGHT, { default = true, link = 'WarningMsg' })
end

function handler.setup(config0, update)
  config = vim.tbl_deep_extend('force', config, config0)
  handler.config = config

  local group = api.nvim_create_augroup('satellite_quickfix', {})

  api.nvim_create_autocmd('ColorScheme', {
    group = group,
    callback = setup_hl,
  })

  setup_hl()

  api.nvim_create_autocmd('QuickFixCmdPost', {
    group = group,
    callback = update,
  })
end

--- @class Satellite.Handlers.Quickfix.Cache
--- @field id integer
--- @field changedtick integer
--- @field bufnr integer buffer the rows were last read for
--- @field buftick integer `changedtick` of that buffer
--- @field rows table<integer,integer[]> Sorted 0-based rows of items, by buffer

local cache --- @type Satellite.Handlers.Quickfix.Cache?

--- Returns the sorted 0-based rows of quickfix items in each buffer, reading the
--- quickfix list only when it or the buffer changed. Editing a buffer shifts the
--- line numbers of its items without changing the list's `changedtick`.
--- @param bufnr integer
--- @return table<integer,integer[]>
local function get_rows(bufnr)
  local info = vim.fn.getqflist({ id = 0, changedtick = 0 })
  local buftick = api.nvim_buf_get_changedtick(bufnr)
  if
    cache
    and cache.id == info.id
    and cache.changedtick == info.changedtick
    and cache.bufnr == bufnr
    and cache.buftick == buftick
  then
    return cache.rows
  end

  local rows = {} --- @type table<integer,integer[]>
  for _, item in ipairs(vim.fn.getqflist()) do
    local buf_rows = rows[item.bufnr]
    if not buf_rows then
      buf_rows = {}
      rows[item.bufnr] = buf_rows
    end
    local lnum = item.lnum --[[@as integer]]
    buf_rows[#buf_rows + 1] = math.max(lnum - 1, 0)
  end
  for _, buf_rows in pairs(rows) do
    table.sort(buf_rows)
  end

  cache = {
    id = info.id,
    changedtick = info.changedtick,
    bufnr = bufnr,
    buftick = buftick,
    rows = rows,
  }
  return rows
end

function handler.update(bufnr, winid)
  local marks = {} --- @type {count: integer}[]
  local map_row = util.row_to_barpos_mapper(winid)
  for _, row in ipairs(get_rows(bufnr)[bufnr] or {}) do
    local pos = map_row(row)

    local count = 1
    if marks[pos] and marks[pos].count then
      count = marks[pos].count + 1
    end

    marks[pos] = {
      count = count,
    }
  end

  local ret = {} --- @type Satellite.Mark[]

  for pos, mark in pairs(marks) do
    ret[#ret + 1] = {
      pos = pos,
      highlight = HIGHLIGHT,
      symbol = config.signs[mark.count] or assert(config.signs[#config.signs]),
    }
  end

  return ret
end

require('satellite.handlers').register(handler)
