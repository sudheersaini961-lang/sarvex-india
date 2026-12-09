import React, { useState } from 'react';
import { X, Heart, ShoppingBag, Trash2 } from 'lucide-react';
import { useMarketplace } from '../lib/marketplaceStore';
import { Product } from '../types/marketplace';

interface WishlistModalProps {
  isOpen: boolean;
  onClose: () => void;
  onSelectProduct: (product: Product) => void;
}

export const WishlistModal: React.FC<WishlistModalProps> = ({
  isOpen,
  onClose,
  onSelectProduct,
}) => {
  const { wishlistIds, products, toggleWishlist, addToCart, marketplaceWritesEnabled, isSupabaseConnected } = useMarketplace();
  const [wishlistError, setWishlistError] = useState<string | null>(null);

  if (!isOpen) return null;

  const wishlistedProducts = products.filter((p) => wishlistIds.includes(p.id));
  const writesBlocked = !marketplaceWritesEnabled;

  const handleAddToCart = async (e: React.MouseEvent, product: Product) => {
    e.stopPropagation();
    setWishlistError(null);
    try {
      await addToCart(product, 1);
    } catch (err: any) {
      setWishlistError(err?.message || 'Unable to add item to cart.');
    }
  };

  const handleRemoveWishlist = async (e: React.MouseEvent, productId: string) => {
    e.stopPropagation();
    setWishlistError(null);
    try {
      await toggleWishlist(productId);
    } catch (err: any) {
      setWishlistError(err?.message || 'Unable to remove item from wishlist.');
    }
  };

  return (
    <div className="fixed inset-0 z-50 bg-black/60 backdrop-blur-xs flex justify-end">
      <div className="bg-white w-full max-w-md h-full flex flex-col shadow-2xl animate-in slide-in-from-right duration-200">
        {/* Header */}
        <div className="px-4 py-3 bg-[#1e3a8a] text-white flex items-center justify-between">
          <div className="flex items-center gap-2">
            <Heart size={20} className="fill-red-400 text-red-400" />
            <h3 className="font-bold text-base">My Wishlist</h3>
            <span className="text-xs bg-blue-800 text-blue-200 px-2 py-0.5 rounded-full font-medium">
              {wishlistedProducts.length} items
            </span>
          </div>
          <button
            onClick={onClose}
            className="p-1 text-blue-200 hover:text-white rounded-full hover:bg-blue-800"
            aria-label="Close"
          >
            <X size={20} />
          </button>
        </div>

        {/* Content */}
        <div className="flex-1 overflow-y-auto p-4 space-y-3">
          {writesBlocked && (
            <div className="p-2.5 bg-amber-50 border border-amber-200 rounded-xl text-xs font-medium text-amber-900">
              Marketplace writes are paused. Wishlist and cart updates are temporarily disabled.
            </div>
          )}

          {wishlistError && (
            <div className="p-2.5 bg-red-50 border border-red-200 rounded-xl text-xs font-medium text-red-700">
              {wishlistError}
            </div>
          )}

          {wishlistedProducts.length === 0 ? (
            <div className="text-center py-16 px-4">
              <div className="w-16 h-16 bg-red-50 text-red-400 rounded-full flex items-center justify-center mx-auto mb-3">
                <Heart size={30} />
              </div>
              <h4 className="font-bold text-gray-800 text-base mb-1">Your Wishlist is Empty</h4>
              <p className="text-xs text-gray-500 mb-4">
                Save products from the marketplace here to revisit or add to your cart later.
              </p>
              <button
                onClick={onClose}
                className="px-5 py-2.5 bg-[#1e3a8a] text-white font-bold text-xs rounded-xl shadow hover:bg-blue-800 transition"
              >
                Browse Products
              </button>
            </div>
          ) : (
            wishlistedProducts.map((product) => (
              <div
                key={product.id}
                onClick={() => {
                  onClose();
                  onSelectProduct(product);
                }}
                className="flex gap-3 p-3 bg-white border border-gray-200 rounded-xl shadow-xs cursor-pointer hover:shadow-md transition tap-effect"
              >
                {product.imageUrl ? (
                  <img
                    src={product.imageUrl}
                    alt={product.title}
                    className="w-18 h-18 rounded-lg object-cover bg-gray-50 shrink-0"
                  />
                ) : (
                  <div className="w-18 h-18 rounded-lg bg-gray-100 flex items-center justify-center text-gray-400 shrink-0">
                    <ShoppingBag size={20} />
                  </div>
                )}
                <div className="flex-1 min-w-0 flex flex-col justify-between">
                  <div>
                    <h4 className="text-xs font-bold text-gray-900 truncate">
                      {product.title}
                    </h4>
                    <p className="text-[10px] text-gray-500">
                      By {product.sellerName}
                    </p>
                    <div className="flex items-baseline gap-1.5 mt-1">
                      <span className="text-xs font-extrabold text-[#1e3a8a]">
                        ₹{product.price.toLocaleString('en-IN')}
                      </span>
                      {product.mrp > product.price && (
                        <span className="text-[10px] text-gray-400 line-through">
                          ₹{product.mrp.toLocaleString('en-IN')}
                        </span>
                      )}
                      {product.isArchived && (
                        <span className="text-[10px] font-bold text-amber-700 bg-amber-50 px-1.5 py-0.5 rounded">
                          Archived
                        </span>
                      )}
                    </div>
                  </div>

                  <div className="flex items-center justify-between mt-2 pt-2 border-t border-gray-100">
                    <button
                      onClick={(e) => void handleAddToCart(e, product)}
                      disabled={writesBlocked || Boolean(product.isArchived) || product.stock === 0}
                      className="text-xs font-bold text-[#1e3a8a] bg-blue-50 hover:bg-blue-100 px-3 py-1 rounded-lg flex items-center gap-1 disabled:opacity-40"
                    >
                      <ShoppingBag size={12} /> {product.isArchived ? 'Archived' : 'Add to Cart'}
                    </button>
                    <button
                      onClick={(e) => void handleRemoveWishlist(e, product.id)}
                      disabled={writesBlocked}
                      className="text-gray-400 hover:text-red-600 p-1 disabled:opacity-40"
                      title="Remove from wishlist"
                    >
                      <Trash2 size={14} />
                    </button>
                  </div>
                </div>
              </div>
            ))
          )}
        </div>
      </div>
    </div>
  );
};
