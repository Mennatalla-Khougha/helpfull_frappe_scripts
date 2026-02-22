

duplicates = frappe.db.sql("""
    SELECT email_group, email, count(*) as count
    FROM `tabEmail Group Member`
    GROUP BY email_group, email
    HAVING count > 1
""", as_dict=True)

print(f"Found {len(duplicates)} duplicate groups.")

for d in duplicates:
    print(f"Fixing {d.email_group} - {d.email} ({d.count} copies)")
    records = frappe.db.sql("""
        SELECT name FROM `tabEmail Group Member`
        WHERE email_group = %s AND email = %s
        ORDER BY creation DESC
    """, (d.email_group, d.email), as_dict=True)
    
    # Keep the first one, delete the rest
    to_delete = [r.name for r in records[1:]]
    if to_delete:
        print(f"Deleting {len(to_delete)} duplicates...")
        frappe.db.delete("Email Group Member", {"name": ["in", to_delete]})

frappe.db.commit()
print("Done.")
