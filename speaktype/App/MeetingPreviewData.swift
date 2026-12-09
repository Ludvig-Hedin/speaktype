#if DEBUG
    import Foundation

    /// Made-up meetings for the offscreen snapshot renderer. Held in memory only.
    struct MeetingPreviewData {
        let upcoming: [UpcomingMeeting]
        let past: [HistoryItem]
        let folders = ["Hum", "Clients", "Interviews"]
        let notes: [UUID: String]
        let summaries: [UUID: String]
        let pricingID = UUID()
        let kickoffID = UUID()
        let failedID = UUID()
        let processingID = UUID()

        init(now: Date, calendar: Calendar = .current) {
            // Round up to the next 5 minutes so times read like real calendar slots.
            let base = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 300).rounded(.up) * 300)
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
            func at(_ day: Date, _ hour: Int, _ minute: Int = 0) -> Date {
                calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
            }
            func event(_ title: String, _ start: Date, minutes: Double, link: String?, people: [String]) -> UpcomingMeeting {
                UpcomingMeeting(
                    id: UUID().uuidString, eventID: UUID().uuidString, title: title, start: start,
                    end: start.addingTimeInterval(minutes * 60), link: link.flatMap(URL.init(string:)), attendees: people)
            }
            upcoming = [
                event("Design review: Hum onboarding", base.addingTimeInterval(25 * 60), minutes: 45,
                      link: "https://meet.google.com/abc-defg-hij", people: ["Maja Lindqvist", "Oskar Berg"]),
                event("Weekly planning", base.addingTimeInterval(3 * 3_600), minutes: 30,
                      link: "https://us02web.zoom.us/j/81234567890", people: ["Sara Holm", "Erik Johansson", "Maja Lindqvist"]),
                event("Call with Anna from Polar", at(tomorrow, 9), minutes: 30,
                      link: "https://teams.microsoft.com/l/meetup-join/19%3ameeting", people: ["Anna Sjöberg"]),
                event("1:1 Ludvig and Sara", at(tomorrow, 11), minutes: 30, link: nil, people: ["Sara Holm"]),
            ]

            let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
            let earlier = calendar.date(byAdding: .day, value: -3, to: calendar.startOfDay(for: now))!
            func meeting(_ id: UUID, _ title: String, _ date: Date, minutes: Double, transcript: String,
                         people: [String], folder: String?, failure: String? = nil) -> HistoryItem {
                var item = HistoryItem(
                    id: id, date: date, transcript: transcript, duration: minutes * 60,
                    audioFileURL: MeetingFiles.mixURL(id: id), modelUsed: "Whisper Large v3 Turbo",
                    failureReason: failure, recordingLanguage: "en", isMeeting: true)
                item.title = title
                item.attendees = people
                item.folder = folder
                item.prepareForDisplay(audioExists: false)
                return item
            }
            let pricingTranscript = """
                Okay, let's start with the hour rule. If one cloud bot hour uses two Pro hours, Pro covers up to seven and a half bot hours a month.
                That keeps us above water on monthly plans. Yearly is close to even in the worst case, but most people will not fill every hour with meetings.
                And the notetaker on the Mac stays free. It uses the same engine as dictation, so it costs us nothing extra.
                Good. I'll put the hour rule in the plan today, and we look at real numbers again in January.
                """
            past = [
                meeting(processingID, "Team sync", now.addingTimeInterval(-40 * 60), minutes: 31, transcript: "",
                        people: ["Sara Holm", "Erik Johansson"], folder: nil,
                        failure: "Meeting audio saved. Retry to transcribe."),
                meeting(UUID(), "Standup", now.addingTimeInterval(-2 * 3_600), minutes: 14,
                        transcript: "Quick round. Sara is on the onboarding copy, Erik on the History search.",
                        people: ["Sara Holm", "Erik Johansson", "Maja Lindqvist", "Oskar Berg"], folder: "Hum"),
                meeting(kickoffID, "Kickoff prep: Nordljus Café", at(yesterday, 15), minutes: 38,
                        transcript: "Let's go through what Nordljus wants from the new site before Thursday.\nThey asked for online booking and a lunch menu that staff can change themselves.",
                        people: ["Emma Nilsson", "Johan Ek"], folder: "Clients"),
                meeting(pricingID, "Hum Pro pricing", at(yesterday, 11), minutes: 52, transcript: pricingTranscript,
                        people: ["Anna Sjöberg"], folder: "Hum"),
                meeting(failedID, "Interview: Wispr Flow user", at(earlier, 10, 30), minutes: 27, transcript: "",
                        people: ["Karin Wallin"], folder: "Interviews",
                        failure: "The transcription service did not answer. Try again."),
            ].sorted { $0.date > $1.date }
            notes = [
                pricingID: "Two Pro hours per bot hour.\nCheck Recall's price per hour for transcription.\nLook at the numbers again in January.",
            ]
            summaries = [
                pricingID: """
                    **Overview**
                    You and Anna agreed how cloud meetings count against Hum Pro's 15 hours, and that the notetaker on the Mac stays free.

                    **Decisions**
                    - One cloud bot hour uses two Pro hours, so Pro gives up to 7.5 bot hours a month.
                    - The Mac notetaker stays free and uses the same engine as dictation.

                    **Action items**
                    - Put the hour rule in the Hum Pro plan (today).
                    - Look at the numbers again in January.
                    """,
            ]
        }
    }
#endif
