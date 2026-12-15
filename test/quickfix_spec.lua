local t = require('test.testutil')
local eq = t.eq
local n = require('test.functional.testnvim')()
local exec_lua = n.exec_lua

local function quickfix_rows()
  n.poke_eventloop()
  return exec_lua(function()
    local ns = vim.api.nvim_get_namespaces()['satellite.Handler.quickfix']
    for _, winid in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(winid).relative == 'win' then
        local rows = {}
        local bufnr = vim.api.nvim_win_get_buf(winid)
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})) do
          rows[#rows + 1] = mark[2]
        end
        table.sort(rows)
        return rows
      end
    end
    return {}
  end)
end

describe('quickfix scrollbars', function()
  before_each(function()
    n.clear()
    exec_lua(function(root)
      vim.opt.runtimepath:prepend(root)
      vim.o.lines = 24
      vim.o.columns = 80
      vim.o.laststatus = 2
      local lines = {}
      for i = 1, 30 do
        lines[i] = 'Line ' .. i
      end
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      require('satellite').setup()
    end, vim.env.SATELLITE_TEST_ROOT)
    n.poke_eventloop()
  end)

  it('places items on their own lines and follows list changes', function()
    exec_lua(function()
      vim.fn.setqflist({
        { bufnr = 1, lnum = 1, text = 'first' },
        { bufnr = 1, lnum = 30, text = 'last' },
      })
      require('satellite.view').refresh_bars()
    end)
    -- The first line maps to the top row and the last line to the bottom row
    -- of the 22-row window.
    eq({ 0, 21 }, quickfix_rows())

    exec_lua(function()
      vim.fn.setqflist({ { bufnr = 1, lnum = 2, text = 'second' } }, 'r')
      require('satellite.view').refresh_bars()
    end)
    eq({ 1 }, quickfix_rows())
  end)

  it('follows items whose lines move after an edit', function()
    exec_lua(function()
      vim.fn.setqflist({ { bufnr = 1, lnum = 20, text = 'middle' } })
      require('satellite.view').refresh_bars()
    end)
    -- 21 * 19 / 29 rows down
    eq({ 14 }, quickfix_rows())

    exec_lua(function()
      -- Adding lines above shifts the item's line number, but not the list's
      -- changedtick.
      vim.api.nvim_buf_set_lines(0, 0, 0, false, vim.split(('x'):rep(10), ''))
      require('satellite.view').refresh_bars()
    end)
    eq(
      30,
      exec_lua(function()
        return vim.fn.getqflist()[1].lnum
      end)
    )
    -- 21 * 29 / 39 rows down
    eq({ 16 }, quickfix_rows())
  end)
end)
