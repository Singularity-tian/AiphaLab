"""Offline tests for dukesky/allpath-trading-agent at 5240812e373ccb49ab13a0d96a2b1f8ada72137e.

Run from that repository root in its test environment with python -m pytest -q -s
and this file's path. Uses upstream fakes and temporary files. No model, network
data, live broker, or actual notifications.
"""
from decimal import Decimal as D
from json import loads

import pytest

from allpath_trade.advisor import consult
from allpath_trade.broker.base import Account, OrderIntent, OrderSide, Position
from allpath_trade.risk.gate import RiskGate, RiskLimits
from tests.test_sentinel import make

PRICE = D("92")
EQUITY = D("9200")


def plan(path, condition, action, *, target=5, horizon="long", cadence="monthly"):
    spec = f"""
name: NVDA
status: active
authorization: confirm
horizon: {horizon}
position: {{ticker: NVDA, target_weight: {target}%}}
rules:
  - {{id: check, type: hard, condition: "{condition}", action: "{action}"}}
review: {{cadence: {cadence}}}
"""
    return make(path, spec, price=str(PRICE), qty="0")


def set_book(sentinel, *, direct=0, fund=0):
    # Each share is 1% of NAV. The simulated ETF has a hypothetical 10% NVDA weight.
    positions = [
        Position(ticker=name, qty=D(qty), avg_entry_price=D("100"),
                 market_value=PRICE * qty, unrealized_pl=(PRICE - 100) * qty)
        for name, qty in [("NVDA", direct), ("QQQ", fund)] if qty
    ]
    cash = EQUITY - sum(p.market_value for p in positions)
    sentinel.broker.get_positions = lambda: positions
    sentinel.broker.get_account = lambda: Account(equity=EQUITY, cash=cash, buying_power=cash)


def tick(sentinel):
    report = sentinel.run_once()
    assert not report.errors and report.strategies_checked == 1, report
    return [result.disposition for result in report.outcomes]


@pytest.mark.parametrize("via_fund", [True, False])
def test_exposure_change(tmp_path, via_fund):
    s, strategies, executor, queue, notifier = plan(tmp_path, "position_weight <= 0.04", "buy $92")
    rows = []
    gate = RiskGate(RiskLimits(max_position_weight=D("0.05")))
    intent = OrderIntent(ticker="NVDA", side=OrderSide.BUY, notional=PRICE, reason="offline")
    for total in (5, 4):
        set_book(s, fund=10 * total if via_fund else 0, direct=0 if via_fund else total)
        c = consult("NVDA", "buy", qty=1, broker=s.broker, data=s.data,
                    strategies=strategies, max_position_weight=D("0.05"))
        allowed = gate.check(intent, account=s.broker.get_account(), positions=s.broker.get_positions(),
                             trades_today=0, is_paper=True, price=PRICE).approved
        # Re-use a single strategy to observe its one-shot state across ticks.
        rows.append((int(c.weight_before * 100), int(c.weight_after * 100), c.floor, allowed, tick(s)))
    print("ETF" if via_fund else "direct", rows)
    if via_fund:
        assert rows == [(0, 1, "go", True, ["queued"]), (0, 1, "go", True, [])]
    else:
        assert rows == [(5, 6, "wait", False, []), (4, 5, "go", True, ["queued"])]
    assert len(queue.list()) == len(notifier.sent) == 1 and not executor.calls


@pytest.mark.parametrize("horizon,cadence,condition,action,expected", [
    ("long", "monthly", "pnl_pct <= -10", "sell all", None),
    ("swing", "weekly", "pnl_pct <= -10", "sell all", None),
    ("long", "weekly", "pnl_pct <= -8 and position_weight < target_weight",
     "buy to target_weight", "buy"),
    ("swing", "weekly", "pnl_pct <= -6", "sell all", "sell"),
])
def test_same_loss(tmp_path, horizon, cadence, condition, action, expected):
    s, _, executor, queue, notifier = plan(tmp_path, condition, action, target=3,
                                           horizon=horizon, cadence=cadence)
    set_book(s, direct=2)
    first = tick(s)
    assert first == (["queued"] if expected else [])
    assert tick(s) == [] and not executor.calls
    assert len(queue.list()) == len(notifier.sent) == int(bool(expected))
    if expected:
        intent = loads(queue.list()[0]["intent"])
        assert intent["side"] == expected
        if expected == "buy":
            assert D(intent["notional"]) == PRICE
        else:
            assert D(intent["qty"]) == 2


def test_notice_without_action(tmp_path):
    s, _, executor, queue, notifier = plan(tmp_path, "price < 95", "sell all")
    set_book(s, direct=0)
    assert tick(s) == ["skipped"]
    assert len(notifier.sent) == 1 and not queue.list() and not executor.calls
    assert tick(s) == [] and len(notifier.sent) == 1
