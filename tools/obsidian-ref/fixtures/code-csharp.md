```csharp
using System;
using System.Collections.Generic;

namespace Demo
{
    [Serializable]
    public class Account : IComparable<Account>
    {
        public string Owner { get; init; } = "nobody";
        private decimal _balance = 10.5m;

        public void Deposit(decimal amount)
        {
            // guard against negatives
            if (amount <= 0) throw new ArgumentException($"bad amount {amount}");
            _balance += amount;
        }

        public int CompareTo(Account other) => _balance.CompareTo(other?._balance ?? 0);
        public static bool IsEmpty(Account a) => a == null || false;
    }
}
```
