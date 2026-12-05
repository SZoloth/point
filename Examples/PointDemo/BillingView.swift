import SwiftUI
import PointSource

struct BillingView: View {
    var body: some View {
        Form {
            Section("Plan") {
                LabeledContent("Current plan", value: "Pro").point("plan")
                LabeledContent("Renews", value: "Jan 4, 2027").point("renews")
                Button("Change plan") {}.point("change-plan")
            }
            Section("Payment method") {
                LabeledContent("Card", value: "•••• 4242").point("card")
                Button("Update card") {}.point("update-card")
            }
            Section("Invoices") {
                InvoiceRow(month: "November 2026", amount: "$20.00")
                InvoiceRow(month: "October 2026", amount: "$20.00")
            }
            HStack {
                Button("Cancel subscription", role: .destructive) {}.point("cancel-subscription")
                Spacer()
                Button("Save") {}.buttonStyle(.borderedProminent).point("billing-save")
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
            Button("Download") {}.point("download-\(month)")
        }
    }
}
