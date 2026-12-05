import SwiftUI
import TackSource

struct BillingView: View {
    var body: some View {
        Form {
            Section("Plan") {
                LabeledContent("Current plan", value: "Pro").tack("plan")
                LabeledContent("Renews", value: "Jan 4, 2027").tack("renews")
                Button("Change plan") {}.tack("change-plan")
            }
            Section("Payment method") {
                LabeledContent("Card", value: "•••• 4242").tack("card")
                Button("Update card") {}.tack("update-card")
            }
            Section("Invoices") {
                InvoiceRow(month: "November 2026", amount: "$20.00")
                InvoiceRow(month: "October 2026", amount: "$20.00")
            }
            HStack {
                Button("Cancel subscription", role: .destructive) {}.tack("cancel-subscription")
                Spacer()
                Button("Save") {}.buttonStyle(.borderedProminent).tack("billing-save")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Billing")
    }
}

struct InvoiceRow: View {
    let month: String
    let amount: String

    var body: some View {
        HStack {
            Text(month)
            Spacer()
            Text(amount).monospacedDigit()
            Button("Download") {}.tack("download-\(month)")
        }
    }
}
