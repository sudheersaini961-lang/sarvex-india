import React, { useState, useEffect } from 'react';
import {
  X,
  Truck,
  ShieldCheck,
  CheckCircle,
  MapPin,
  User,
  Check,
  BookmarkCheck,
} from 'lucide-react';
import { useMarketplace } from '../lib/marketplaceStore';
import { Order, CustomerAddress } from '../types/marketplace';

export const INDIAN_STATES = [
  'Andhra Pradesh',
  'Arunachal Pradesh',
  'Assam',
  'Bihar',
  'Chhattisgarh',
  'Delhi',
  'Goa',
  'Gujarat',
  'Haryana',
  'Himachal Pradesh',
  'Jammu and Kashmir',
  'Jharkhand',
  'Karnataka',
  'Kerala',
  'Madhya Pradesh',
  'Maharashtra',
  'Manipur',
  'Meghalaya',
  'Mizoram',
  'Nagaland',
  'Odisha',
  'Punjab',
  'Rajasthan',
  'Sikkim',
  'Tamil Nadu',
  'Telangana',
  'Tripura',
  'Uttar Pradesh',
  'Uttarakhand',
  'West Bengal',
];

interface CheckoutModalProps {
  isOpen: boolean;
  onClose: () => void;
  onOrderSuccess: (order: Order) => void;
  onOpenAuth?: () => void;
}

export const CheckoutModal: React.FC<CheckoutModalProps> = ({
  isOpen,
  onClose,
  onOrderSuccess,
  onOpenAuth,
}) => {
  const {
    cart,
    cartTotalAmount,
    placeOrder,
    currentUser,
    addresses,
    saveCustomerAddress,
    marketplaceWritesEnabled,
    isSupabaseConnected,
  } = useMarketplace();

  const writesBlocked = !marketplaceWritesEnabled;
  const writesFrozenNotice = isSupabaseConnected && !marketplaceWritesEnabled;
  const hasArchivedItem = cart.some((item) => Boolean(item.product.isArchived));

  const [selectedAddressId, setSelectedAddressId] = useState<string>('new');
  const [addressLabel, setAddressLabel] = useState('Home');
  const [fullName, setFullName] = useState('');
  const [phone, setPhone] = useState('');
  const [address, setAddress] = useState('');
  const [city, setCity] = useState('');
  const [state, setState] = useState('Maharashtra');
  const [pincode, setPincode] = useState('');
  const [saveAddressForLater, setSaveAddressForLater] = useState(true);
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [errorMsg, setErrorMsg] = useState('');

  const applySavedAddress = (addr: CustomerAddress) => {
    setSelectedAddressId(addr.id);
    setAddressLabel(addr.label);
    setFullName(addr.fullName);
    setPhone(addr.phone);
    setAddress(addr.addressLine);
    setCity(addr.city);
    setState(addr.state || 'Maharashtra');
    setPincode(addr.pincode);
    setSaveAddressForLater(false);
  };

  useEffect(() => {
    if (!isOpen) return;
    setErrorMsg('');
    if (addresses.length > 0) {
      const def = addresses.find((a) => a.isDefault) || addresses[0];
      applySavedAddress(def);
    } else if (currentUser) {
      setSelectedAddressId('new');
      setFullName(currentUser.fullName || '');
      setPhone(currentUser.phone || '');
      setAddress(currentUser.address || '');
      setCity(currentUser.city || '');
      setState(currentUser.state || 'Maharashtra');
      setPincode(currentUser.pincode || '');
      setSaveAddressForLater(true);
    }
  }, [isOpen, currentUser?.id, addresses.length]);

  if (!isOpen) return null;

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setErrorMsg('');

    if (writesBlocked) {
      setErrorMsg(
        writesFrozenNotice
          ? 'Marketplace writes are currently paused. COD order placement is temporarily disabled.'
          : 'Connect Supabase and ensure marketplace writes are enabled before placing an order.'
      );
      return;
    }

    if (hasArchivedItem) {
      setErrorMsg('Your cart contains an archived item. Remove it before placing an order.');
      return;
    }

    if (!currentUser) {
      setErrorMsg(
        'Authentication required: Please log in or create an account to place a Cash on Delivery order.'
      );
      if (onOpenAuth) onOpenAuth();
      return;
    }

    if (
      !fullName.trim() ||
      !phone.trim() ||
      !address.trim() ||
      !city.trim() ||
      !state.trim() ||
      !pincode.trim()
    ) {
      setErrorMsg('Please fill in all delivery address fields including State.');
      return;
    }

    if (address.trim().length < 5) {
      setErrorMsg('Detailed delivery address must be at least 5 characters.');
      return;
    }

    if (!/^[0-9]{10}$/.test(phone.trim())) {
      setErrorMsg('Please enter a valid 10-digit Indian mobile number.');
      return;
    }

    if (!/^[1-9][0-9]{5}$/.test(pincode.trim())) {
      setErrorMsg('Please enter a valid 6-digit Indian PIN code (first digit 1-9).');
      return;
    }

    if (cart.length === 0) {
      setErrorMsg('Your cart is empty.');
      return;
    }

    setIsSubmitting(true);
    try {
      if (saveAddressForLater && selectedAddressId === 'new') {
        try {
          await saveCustomerAddress({
            label: addressLabel.trim() || 'Home',
            fullName: fullName.trim(),
            phone: phone.trim(),
            addressLine: address.trim(),
            city: city.trim(),
            state: state.trim(),
            pincode: pincode.trim(),
            isDefault: addresses.length === 0,
          });
        } catch {
          // Do not block order placement if optional address-book save hits a non-critical error
        }
      }

      const order = await placeOrder({
        customerName: fullName.trim(),
        customerPhone: phone.trim(),
        customerEmail: currentUser?.email,
        shippingAddress: address.trim(),
        city: city.trim(),
        state: state.trim(),
        pincode: pincode.trim(),
      });

      setIsSubmitting(false);
      onClose();
      onOrderSuccess(order);
    } catch (err: any) {
      setIsSubmitting(false);
      setErrorMsg(err?.message || 'Could not place order. Please try again.');
    }
  };

  return (
    <div className="fixed inset-0 z-50 bg-black/60 backdrop-blur-xs flex justify-center items-end sm:items-center p-0 sm:p-4">
      <div className="bg-white w-full max-w-lg max-h-[94vh] rounded-t-2xl sm:rounded-2xl flex flex-col overflow-hidden shadow-2xl animate-in slide-in-from-bottom duration-200">
        {/* Header */}
        <div className="px-4 py-3 bg-[#1e3a8a] text-white flex items-center justify-between">
          <div>
            <h3 className="font-bold text-base flex items-center gap-1.5">
              <Truck size={18} className="text-orange-400" />
              Cash on Delivery Checkout
            </h3>
            <p className="text-[11px] text-blue-200">Doorstep Delivery • Pay When Received</p>
          </div>
          <button
            onClick={onClose}
            className="p-1 text-blue-200 hover:text-white rounded-full"
            aria-label="Close"
          >
            <X size={20} />
          </button>
        </div>

        {/* Scrollable Form Body */}
        <form onSubmit={handleSubmit} className="flex-1 overflow-y-auto p-4 space-y-4">
          {writesBlocked && (
            <div className="p-3 bg-amber-50 border border-amber-200 text-amber-900 text-xs rounded-xl font-medium">
              Marketplace writes are paused by the safety freeze. Order placement is temporarily disabled.
            </div>
          )}

          {errorMsg && (
            <div className="p-3 bg-red-50 border border-red-200 text-red-700 text-xs rounded-xl font-medium">
              {errorMsg}
            </div>
          )}

          {!currentUser && (
            <div className="p-3 bg-amber-50 border border-amber-200 rounded-xl text-xs space-y-2">
              <div className="flex items-center justify-between">
                <span className="font-semibold text-amber-900 flex items-center gap-1.5">
                  <ShieldCheck size={16} className="text-[#f97316]" /> Login Required for COD
                </span>
                {onOpenAuth && (
                  <button
                    type="button"
                    onClick={onOpenAuth}
                    className="px-2.5 py-1 bg-[#1e3a8a] text-white text-[11px] font-bold rounded-lg hover:bg-blue-900"
                  >
                    Log In / Register
                  </button>
                )}
              </div>
              <p className="text-[11px] text-amber-800 leading-tight">
                To protect buyers and sellers, Cash on Delivery checkout requires an authenticated SARVEX account.
              </p>
            </div>
          )}

          {/* Saved Address Book Selector */}
          {currentUser && addresses.length > 0 && (
            <div className="space-y-2">
              <div className="flex items-center justify-between">
                <h4 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
                  <BookmarkCheck size={14} className="text-[#1e3a8a]" /> Saved Addresses
                </h4>
                <button
                  type="button"
                  onClick={() => {
                    setSelectedAddressId('new');
                    setAddressLabel('Home');
                    setFullName(currentUser.fullName || '');
                    setPhone(currentUser.phone || '');
                    setAddress('');
                    setCity('');
                    setState('Maharashtra');
                    setPincode('');
                    setSaveAddressForLater(true);
                  }}
                  className={`text-[11px] font-bold px-2 py-0.5 rounded-lg border ${
                    selectedAddressId === 'new'
                      ? 'bg-[#1e3a8a] text-white border-[#1e3a8a]'
                      : 'text-[#1e3a8a] border-blue-200 bg-blue-50'
                  }`}
                >
                  + New Address
                </button>
              </div>
              <div className="grid grid-cols-1 gap-1.5">
                {addresses.map((addr) => {
                  const selected = selectedAddressId === addr.id;
                  return (
                    <button
                      type="button"
                      key={addr.id}
                      onClick={() => applySavedAddress(addr)}
                      className={`text-left p-2.5 rounded-xl border text-xs transition ${
                        selected
                          ? 'bg-blue-50 border-[#1e3a8a] ring-1 ring-[#1e3a8a]'
                          : 'bg-gray-50 border-gray-200 hover:bg-gray-100'
                      }`}
                    >
                      <div className="flex items-center justify-between mb-0.5">
                        <span className="font-bold text-gray-900">
                          {addr.label} • {addr.fullName}
                        </span>
                        {addr.isDefault && (
                          <span className="text-[10px] font-bold text-emerald-700 bg-emerald-100 px-1.5 py-0.5 rounded">
                            Default
                          </span>
                        )}
                      </div>
                      <p className="text-[11px] text-gray-600 truncate">
                        {addr.addressLine}, {addr.city}, {addr.state} - {addr.pincode}
                      </p>
                      <p className="text-[10px] text-gray-500 font-mono">+91 {addr.phone}</p>
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          {/* Delivery Address Section */}
          <div className="space-y-3">
            <h4 className="text-xs font-bold text-gray-900 uppercase tracking-wider flex items-center gap-1.5">
              <MapPin size={14} className="text-[#f97316]" /> Delivery Details (India)
            </h4>

            <div>
              <label className="text-[11px] font-semibold text-gray-700 block mb-1">
                Full Name *
              </label>
              <div className="relative">
                <User size={15} className="absolute left-3 top-2.5 text-gray-400" />
                <input
                  type="text"
                  required
                  value={fullName}
                  onChange={(e) => setFullName(e.target.value)}
                  placeholder="Your full name"
                  className="w-full text-xs pl-9 pr-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
            </div>

            <div>
              <label className="text-[11px] font-semibold text-gray-700 block mb-1">
                10-Digit Mobile Number *
              </label>
              <div className="relative flex">
                <span className="inline-flex items-center px-2.5 text-xs font-bold bg-gray-100 border border-r-0 border-gray-300 rounded-l-lg text-gray-700">
                  +91
                </span>
                <input
                  type="tel"
                  required
                  maxLength={10}
                  value={phone}
                  onChange={(e) => setPhone(e.target.value.replace(/\D/g, ''))}
                  placeholder="10-digit mobile number"
                  className="w-full text-xs px-3 py-2 border border-gray-300 rounded-r-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
            </div>

            <div>
              <label className="text-[11px] font-semibold text-gray-700 block mb-1">
                House / Flat No., Building & Street Address *
              </label>
              <textarea
                required
                rows={2}
                value={address}
                onChange={(e) => setAddress(e.target.value)}
                placeholder="House No., Street Name, Colony / Landmark"
                className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
              />
            </div>

            <div className="grid grid-cols-2 gap-2">
              <div>
                <label className="text-[11px] font-semibold text-gray-700 block mb-1">
                  City / District *
                </label>
                <input
                  type="text"
                  required
                  value={city}
                  onChange={(e) => setCity(e.target.value)}
                  placeholder="e.g. New Delhi"
                  className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>

              <div>
                <label className="text-[11px] font-semibold text-gray-700 block mb-1">
                  State *
                </label>
                <select
                  required
                  value={state}
                  onChange={(e) => setState(e.target.value)}
                  className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg bg-white focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                >
                  {INDIAN_STATES.map((s) => (
                    <option key={s} value={s}>
                      {s}
                    </option>
                  ))}
                </select>
              </div>
            </div>

            <div className="grid grid-cols-2 gap-2">
              <div>
                <label className="text-[11px] font-semibold text-gray-700 block mb-1">
                  Postal PIN Code (6 digits) *
                </label>
                <input
                  type="text"
                  pattern="[1-9][0-9]{5}"
                  maxLength={6}
                  required
                  value={pincode}
                  onChange={(e) => setPincode(e.target.value.replace(/\D/g, ''))}
                  placeholder="110016"
                  className="w-full text-xs px-3 py-2 border border-gray-300 rounded-lg font-mono focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                />
              </div>
              {selectedAddressId === 'new' && currentUser && (
                <div>
                  <label className="text-[11px] font-semibold text-gray-700 block mb-1">
                    Address Label
                  </label>
                  <select
                    value={addressLabel}
                    onChange={(e) => setAddressLabel(e.target.value)}
                    className="w-full text-xs px-2.5 py-2 border border-gray-300 rounded-lg bg-white focus:ring-2 focus:ring-[#1e3a8a] focus:outline-none"
                  >
                    <option value="Home">Home</option>
                    <option value="Office">Office</option>
                    <option value="Other">Other</option>
                  </select>
                </div>
              )}
            </div>

            {selectedAddressId === 'new' && currentUser && (
              <label className="flex items-center gap-2 text-xs text-gray-700 pt-1 cursor-pointer">
                <input
                  type="checkbox"
                  checked={saveAddressForLater}
                  onChange={(e) => setSaveAddressForLater(e.target.checked)}
                  className="rounded border-gray-300 text-[#1e3a8a]"
                />
                <span>Save this delivery address to my address book</span>
              </label>
            )}
          </div>

          {/* Payment Method Selector */}
          <div className="border border-emerald-200 bg-emerald-50/60 rounded-xl p-3.5 space-y-2">
            <div className="flex items-center justify-between">
              <span className="text-xs font-bold text-emerald-950 flex items-center gap-1.5">
                <ShieldCheck size={16} className="text-emerald-600" />
                Payment Method: Cash on Delivery
              </span>
              <span className="w-5 h-5 rounded-full bg-emerald-600 text-white flex items-center justify-center">
                <Check size={12} strokeWidth={3} />
              </span>
            </div>
            <p className="text-[11px] text-emerald-800 leading-normal">
              Zero advance payment. Pay ₹{cartTotalAmount.toLocaleString('en-IN')} at delivery when your package arrives.
            </p>
          </div>

          {/* Order Summary Mini-List */}
          <div className="bg-gray-50 rounded-xl p-3 border border-gray-200">
            <h5 className="text-[11px] font-bold text-gray-700 uppercase tracking-wider mb-2">
              Order Items ({cart.length})
            </h5>
            <div className="space-y-1.5 max-h-28 overflow-y-auto">
              {cart.map((item) => (
                <div key={item.product.id} className="flex justify-between text-xs text-gray-600">
                  <span className="truncate max-w-[220px]">
                    {item.quantity}x {item.product.title}
                  </span>
                  <span className="font-semibold text-gray-900 shrink-0">
                    ₹{(item.product.price * item.quantity).toLocaleString('en-IN')}
                  </span>
                </div>
              ))}
            </div>
            <div className="border-t border-gray-200 mt-2 pt-2 flex justify-between text-xs font-extrabold text-gray-900">
              <span>Total Payable Amount</span>
              <span className="text-base text-[#1e3a8a]">
                ₹{cartTotalAmount.toLocaleString('en-IN')}
              </span>
            </div>
          </div>

          <div className="pt-2">
            <button
              type="submit"
              disabled={isSubmitting || cart.length === 0 || writesBlocked || hasArchivedItem}
              className="w-full py-3.5 bg-gradient-to-r from-[#ea580c] to-[#f97316] hover:from-orange-600 hover:to-orange-700 text-white font-black text-sm rounded-xl shadow-lg transition tap-effect flex items-center justify-center gap-2 disabled:opacity-50"
            >
              {isSubmitting ? (
                <span>Confirming Order...</span>
              ) : writesBlocked ? (
                <span>Checkout Paused (Write Freeze Active)</span>
              ) : (
                <>
                  <CheckCircle size={18} />
                  <span>
                    Place Cash on Delivery Order (₹{cartTotalAmount.toLocaleString('en-IN')})
                  </span>
                </>
              )}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
};
