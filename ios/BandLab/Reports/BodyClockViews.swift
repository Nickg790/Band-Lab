import SwiftUI

private func clockSection(_ s: String) -> some View {
    Text(s).font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
}

private func clockCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 10, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
}

// MARK: - body clock

/// Small card in InsightsStack.
struct BodyClockCard: View {
    @ObservedObject var clock = BodyClock.shared

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath").font(.title3).foregroundStyle(Theme.sleep).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("BODY CLOCK").font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(.secondary)
                Text(line).font(.subheadline)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var line: String {
        guard let r = clock.result else { return clock.busy ? "Analysing your nights…" : "Not analysed yet" }
        guard r.enough, let low = r.lowPoint, let type = r.chronotype else {
            let more = BodyClockResult.minNights - r.nightsUsed
            return "Needs \(more) more night\(more == 1 ? "" : "s") of band data"
        }
        return "Low point ≈ \(BodyClockMath.clock(low)) · \(type.rawValue) · estimate"
    }
}

struct BodyClockDetail: View {
    @EnvironmentObject var engine: Engine
    @ObservedObject var clock = BodyClock.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let r = clock.result, r.enough, let low = r.lowPoint {
                    clockCard {
                        clockSection("YOUR BODY-CLOCK LOW POINT")
                        Text("≈ \(BodyClockMath.clock(low))").font(.system(size: 40, weight: .bold)).monospacedDigit()
                        if let t = r.chronotype {
                            Text(t.rawValue).font(.headline).foregroundStyle(Theme.sleep)
                            Text(t.blurb).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text("From \(r.nightsUsed) nights. Estimate.").font(.caption).foregroundStyle(.secondary)
                    }
                    markers(r)
                    wake(r)
                    window(r)
                    socialJetLag(r)
                } else {
                    clockCard {
                        clockSection("BODY CLOCK")
                        if let r = clock.result {
                            let more = BodyClockResult.minNights - r.nightsUsed
                            Text("Needs \(max(1, more)) more night\(more == 1 ? "" : "s") with band data (\(r.nightsUsed) of \(BodyClockResult.minNights) so far).")
                        } else {
                            Text(clock.busy ? "Analysing your nights…" : "Not analysed yet.")
                        }
                    }
                }
                about
            }
            .padding()
        }
        .navigationTitle("Body clock")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if clock.result == nil { clock.refresh(nights: engine.nights) } }
    }

    private func markers(_ r: BodyClockResult) -> some View {
        clockCard {
            clockSection("HOW WE FOUND IT")
            row("Lowest heart rate (30-min average)", r.hrLow.map(BodyClockMath.clock) ?? "–")
            row("Warmest wrist skin", r.tempPeak.map(BodyClockMath.clock) ?? "–")
            row("Sleep midpoint", r.midpoint.map(BodyClockMath.clock) ?? "–")
        }
    }

    @ViewBuilder private func wake(_ r: BodyClockResult) -> some View {
        if let w = r.wake, let gap = r.wakeGap {
            let good = gap >= 120, close = gap < 60
            clockCard {
                clockSection(r.wakeIsAlarm ? "YOUR ALARM" : "YOUR USUAL WEEKDAY WAKE")
                HStack {
                    Text(BodyClockMath.clock(w)).font(.title2.weight(.bold)).monospacedDigit()
                    Spacer()
                    Text(gap >= 0 ? "\(BodyClockMath.hm(gap)) after the low point" : "\(BodyClockMath.hm(gap)) before the low point")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(good ? Theme.green : close ? Theme.red : Theme.yellow)
                }
                Text(good ? "Good: you wake well after your body-clock low point, when your body is already warming up."
                     : close ? "Close to or before your low point: mornings may feel groggy. A later wake or an earlier body clock (morning light, earlier bedtime) helps."
                     : "A bit close to your low point. Waking an hour later, or getting bright light early, may make mornings easier.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func window(_ r: BodyClockResult) -> some View {
        if let bed = r.bedWindow, let wake = r.wakeWindow {
            clockCard {
                clockSection("SUGGESTED WINDOW")
                row("Bedtime", "\(BodyClockMath.clock(bed.lowerBound)) – \(BodyClockMath.clock(bed.upperBound))")
                row("Wake", "\(BodyClockMath.clock(wake.lowerBound)) – \(BodyClockMath.clock(wake.upperBound))")
                Text("Wake 2–3 h after the low point; bedtime leaves room for your sleep need (\(BodyClockMath.hm(r.sleepNeedMin))) plus ~15 min to fall asleep.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func socialJetLag(_ r: BodyClockResult) -> some View {
        clockCard {
            clockSection("SOCIAL JET LAG")
            if let sjl = r.socialJetLag, let wd = r.weekdayMid, let we = r.weekendMid {
                HStack {
                    Text(BodyClockMath.hm(sjl)).font(.title2.weight(.bold)).monospacedDigit()
                        .foregroundStyle(abs(sjl) < 60 ? Theme.green : abs(sjl) < 120 ? Theme.yellow : Theme.red)
                    Text(sjl >= 0 ? "later on weekends" : "earlier on weekends").foregroundStyle(.secondary)
                }
                row("Weekday sleep midpoint", BodyClockMath.clock(wd))
                row("Weekend sleep midpoint", BodyClockMath.clock(we))
                Text(abs(sjl) < 60 ? "Small: your weekend rhythm matches your week."
                     : "Shifting your sleep on weekends is like flying across time zones every week. Keeping it under an hour helps Monday mornings.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Needs at least 2 weekday and 2 weekend nights (last 4 weeks).").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var about: some View {
        Text("This is an estimate from your band's heart rate and wrist temperature, not a lab measurement. Your heart rate is lowest and your wrist warmest around the time your core body temperature bottoms out — the low point of your body clock. Late nights, alcohol, illness or a hot room can shift a single night, so it uses the average of up to 14 nights.")
            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.subheadline)
            Spacer()
            Text(v).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }
}
