//
//  OccasionSheet.swift
//  Gifted
//
//  Sets the date a wishlist is for. Friends see a countdown and get reminders before it.
//

import SwiftUI

struct OccasionSheet: View {
    let list: Wishlist

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var hasDate = false
    @State private var date = Date.now
    @State private var repeatsYearly = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Has a date", isOn: $hasDate.animation())
                    if hasDate {
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                        Toggle("Every year", isOn: $repeatsYearly)
                    }
                } footer: {
                    Text(hasDate
                         ? "Friends see a countdown to \u{201C}\(list.name)\u{201D} and get a reminder two weeks before. \(repeatsYearly ? "Good for birthdays and Christmas." : "")"
                         : "Add a date if this list is for an occasion, like a birthday.")
                }
            }
            .navigationTitle("Occasion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        library.setOccasion(of: list, date: hasDate ? date : nil, repeatsYearly: repeatsYearly)
                        dismiss()
                    }
                }
            }
            .onAppear {
                hasDate = list.occasionDate != nil
                date = list.occasionDate.map { OccasionDay.local($0) } ?? .now
                repeatsYearly = list.occasionRepeatsYearly
            }
        }
        .presentationDetents([.medium])
    }
}
