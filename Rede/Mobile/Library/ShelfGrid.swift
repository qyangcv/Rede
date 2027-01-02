import SwiftUI
import UIKit

struct ShelfGrid<Item: Identifiable, Cell: View>: View where Item.ID: Sendable {
    let items: [Item]
    let minCardWidth: CGFloat
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    @ViewBuilder let cell: (Item) -> Cell

    var body: some View {
        ShelfGridRepresentable(
            items: items,
            layout: ShelfGridLayoutMetrics(
                minCardWidth: minCardWidth,
                columnSpacing: columnSpacing,
                rowSpacing: rowSpacing,
                horizontalPadding: horizontalPadding,
                verticalPadding: verticalPadding
            ),
            cell: cell
        )
        .ignoresSafeArea()
    }
}

private struct ShelfGridLayoutMetrics: Equatable {
    let minCardWidth: CGFloat
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
}

private final class ShelfGridLayoutBox {
    var metrics: ShelfGridLayoutMetrics

    init(metrics: ShelfGridLayoutMetrics) {
        self.metrics = metrics
    }
}

private struct ShelfGridRepresentable<Item: Identifiable, Cell: View>: UIViewControllerRepresentable where Item.ID: Sendable {
    let items: [Item]
    let layout: ShelfGridLayoutMetrics
    let cell: (Item) -> Cell

    func makeUIViewController(context: Context) -> ShelfGridController<Item, Cell> {
        ShelfGridController(items: items, layout: layout, cellBuilder: cell)
    }

    func updateUIViewController(_ controller: ShelfGridController<Item, Cell>, context: Context) {
        controller.update(items: items, layout: layout, cellBuilder: cell)
    }
}

private final class ShelfGridCell: UICollectionViewCell {
    var generation = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        contentView.clipsToBounds = false
        backgroundConfiguration = .clear()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }
}

private final class ShelfGridController<Item: Identifiable, Cell: View>: UICollectionViewController where Item.ID: Sendable {
    private let layoutBox: ShelfGridLayoutBox
    private var cellBuilder: (Item) -> Cell
    private var itemsByID: [Item.ID: Item]
    private var pendingIDs: [Item.ID]
    private var appliedIDs: [Item.ID] = []
    private var hasAppliedSnapshot = false
    private var generation = 0
    private var dataSource: UICollectionViewDiffableDataSource<Int, Item.ID>?

    init(items: [Item], layout: ShelfGridLayoutMetrics, cellBuilder: @escaping (Item) -> Cell) {
        let box = ShelfGridLayoutBox(metrics: layout)
        self.layoutBox = box
        self.cellBuilder = cellBuilder
        self.itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        self.pendingIDs = items.map(\.id)
        let compositional = UICollectionViewCompositionalLayout { _, environment in
            Self.makeSection(metrics: box.metrics, environment: environment)
        }
        super.init(collectionViewLayout: compositional)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .automatic
        collectionView.alwaysBounceVertical = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.allowsSelection = false
        setContentScrollView(collectionView, for: .top)
        setContentScrollView(collectionView, for: .bottom)

        let registration = UICollectionView.CellRegistration<ShelfGridCell, Item.ID> { [weak self] cell, _, id in
            self?.configure(cell, id: id)
        }
        dataSource = UICollectionViewDiffableDataSource<Int, Item.ID>(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
        applySnapshotIfNeeded()
    }

    func update(items: [Item], layout: ShelfGridLayoutMetrics, cellBuilder: @escaping (Item) -> Cell) {
        let layoutChanged = layoutBox.metrics != layout
        layoutBox.metrics = layout
        self.cellBuilder = cellBuilder
        self.itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        self.pendingIDs = items.map(\.id)
        generation += 1

        guard isViewLoaded else { return }
        if layoutChanged {
            collectionView.collectionViewLayout.invalidateLayout()
        }
        applySnapshotIfNeeded()
        reconfigureVisibleCells()
    }

    override func collectionView(_ collectionView: UICollectionView,
                                 willDisplay cell: UICollectionViewCell,
                                 forItemAt indexPath: IndexPath) {
        guard let gridCell = cell as? ShelfGridCell,
              gridCell.generation != generation,
              let id = dataSource?.itemIdentifier(for: indexPath) else { return }
        configure(gridCell, id: id)
    }

    private func applySnapshotIfNeeded() {
        guard let dataSource, !hasAppliedSnapshot || pendingIDs != appliedIDs else { return }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Item.ID>()
        snapshot.appendSections([0])
        snapshot.appendItems(pendingIDs, toSection: 0)
        let shouldAnimate = hasAppliedSnapshot && collectionView.window != nil
        appliedIDs = pendingIDs
        hasAppliedSnapshot = true
        dataSource.apply(snapshot, animatingDifferences: shouldAnimate)
    }

    private func reconfigureVisibleCells() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) as? ShelfGridCell,
                  cell.generation != generation,
                  let id = dataSource?.itemIdentifier(for: indexPath) else { continue }
            configure(cell, id: id)
        }
    }

    private func configure(_ cell: ShelfGridCell, id: Item.ID) {
        guard let item = itemsByID[id] else { return }
        cell.generation = generation
        cell.contentConfiguration = UIHostingConfiguration {
            cellBuilder(item)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .margins(.all, 0)
    }

    private static func makeSection(metrics: ShelfGridLayoutMetrics,
                                    environment: any NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let containerWidth = environment.container.effectiveContentSize.width
        let available = max(0, containerWidth - metrics.horizontalPadding * 2)
        let columns = max(1, Int((available + metrics.columnSpacing) / (metrics.minCardWidth + metrics.columnSpacing)))
        let itemWidth = max(metrics.minCardWidth,
                            (available - metrics.columnSpacing * CGFloat(columns - 1)) / CGFloat(columns))
        let estimatedHeight = max(120, itemWidth * 1.5 + 48)
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1 / CGFloat(columns)),
            heightDimension: .estimated(estimatedHeight)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1),
            heightDimension: .estimated(estimatedHeight)
        )
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: groupSize,
            repeatingSubitem: item,
            count: columns
        )
        group.interItemSpacing = .fixed(metrics.columnSpacing)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = metrics.rowSpacing
        section.contentInsets = NSDirectionalEdgeInsets(
            top: metrics.verticalPadding,
            leading: metrics.horizontalPadding,
            bottom: metrics.verticalPadding,
            trailing: metrics.horizontalPadding
        )
        return section
    }
}
